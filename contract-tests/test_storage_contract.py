"""Exercise the shipped SQL with real SQLite, including process death and retries."""
import multiprocessing
from pathlib import Path
import sqlite3
import tempfile
import unittest

SCHEMA = Path(__file__).resolve().parents[1] / "Sources/NotifdexCore/schema.sql"
INSERT = """INSERT INTO observations
(source_id, source_event_id, run_id, captured_at, origin, title, subtitle, body,
 accessibility_description, parser_version)
VALUES ('device:notificationcenter', ?, 'run', 10, 'iphone', 'Alex', '', ?, ?, 1)
ON CONFLICT(source_id, source_event_id, origin, title, subtitle, body,
            accessibility_description, parser_version) DO NOTHING"""


def crash_during_write(path, ready):
    connection = sqlite3.connect(path)
    connection.execute("BEGIN IMMEDIATE")
    connection.execute(INSERT, ("uncommitted", "Hello", "X, Alex, Hello, from iPhone"))
    ready.send(True)
    ready.recv()  # Parent terminates this process before COMMIT.


def readonly_wal_reader_worker(path, result_pipe):
    uri = f"file:{path}?mode=ro"
    conn = sqlite3.connect(uri, uri=True, timeout=5.0)
    try:
        conn.execute("PRAGMA query_only = ON")
        write_rejected = False
        try:
            conn.execute(INSERT, ("ro-illegal", "Nope", "X, Alex, Nope, from iPhone"))
        except sqlite3.OperationalError:
            write_rejected = True

        max_count = 0
        for _ in range(25):
            count = conn.execute("SELECT count(*) FROM observations").fetchone()[0]
            if count < max_count:
                result_pipe.send(("non_monotonic", count, max_count))
                return
            max_count = count
        result_pipe.send(("ok", write_rejected, max_count))
    finally:
        conn.close()


class StorageContract(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.path = str(Path(self.directory.name) / "test.db")
        self.db = sqlite3.connect(self.path)
        self.addCleanup(self.db.close)
        self.db.execute("PRAGMA journal_mode=WAL")
        self.db.execute("PRAGMA synchronous=FULL")
        self.db.execute("PRAGMA foreign_keys=ON")
        self.db.executescript(SCHEMA.read_text())
        self.db.execute("INSERT INTO capture_runs VALUES ('run', 1, 1, NULL)")
        self.db.commit()

    def record(self, event_id="a", body="Hello"):
        self.db.execute(INSERT, (event_id, body, f"X, Alex, {body}, from iPhone"))

    def count(self):
        return self.db.execute("SELECT count(*) FROM observations").fetchone()[0]

    def test_replay_then_identical_second_message(self):
        self.record()
        self.record()
        self.record("b")
        self.assertEqual(self.count(), 2)

    def test_changed_redacted_preview_is_a_revision(self):
        self.record(body="New message")
        self.record(body="Actual preview")
        self.assertEqual(self.count(), 2)

    def test_foreign_key_failure_rolls_back_whole_batch(self):
        with self.assertRaises(sqlite3.IntegrityError), self.db:
            self.record()
            self.db.execute("INSERT INTO person_observations VALUES (1, 'missing', 'manual')")
        self.assertEqual(self.count(), 0)

    def test_crash_before_commit_then_retry(self):
        parent, child = multiprocessing.Pipe()
        process = multiprocessing.Process(target=crash_during_write, args=(self.path, child))
        process.start()
        try:
            self.assertTrue(parent.poll(10), "Child did not reach uncommitted write")
            self.assertTrue(parent.recv())
        finally:
            process.terminate()
            process.join(10)
            parent.close()
            child.close()
        self.assertFalse(process.is_alive())
        self.assertEqual(self.count(), 0)
        self.record("uncommitted")
        self.db.commit()
        self.assertEqual(self.count(), 1)
        self.assertEqual(self.db.execute("PRAGMA integrity_check").fetchone()[0], "ok")

    def test_commit_survives_reopen_and_replay(self):
        self.record()
        self.db.commit()
        self.db.close()
        self.db = sqlite3.connect(self.path)
        self.addCleanup(self.db.close)
        self.record()
        self.assertEqual(self.count(), 1)

    def test_two_writers_retry_without_duplicates(self):
        other = sqlite3.connect(self.path, timeout=0)
        self.addCleanup(other.close)
        self.db.execute("BEGIN IMMEDIATE")
        self.record()
        with self.assertRaises(sqlite3.OperationalError):
            other.execute(INSERT, ("a", "Hello", "X, Alex, Hello, from iPhone"))
        self.db.commit()
        other.execute(INSERT, ("a", "Hello", "X, Alex, Hello, from iPhone"))
        other.commit()
        self.assertEqual(self.count(), 1)

    def test_display_name_does_not_automatically_create_person(self):
        self.record()
        self.assertEqual(self.db.execute("SELECT count(*) FROM people").fetchone()[0], 0)
        self.assertEqual(self.db.execute("SELECT count(*) FROM person_observations").fetchone()[0], 0)

    def test_gap_recovery_retains_evidence(self):
        self.db.execute("INSERT INTO coverage_gaps(run_id, reason, started_at) VALUES ('run', 'sleep', 2)")
        self.db.execute("UPDATE coverage_gaps SET ended_at=4, recovery_scanned_at=4")
        self.assertEqual(self.db.execute("SELECT reason, started_at, ended_at FROM coverage_gaps").fetchone(),
                         ("sleep", 2, 4))

    def test_multiprocess_readonly_wal_reader_under_active_writes(self):
        parent, child = multiprocessing.Pipe()
        process = multiprocessing.Process(target=readonly_wal_reader_worker, args=(self.path, child))
        process.start()
        try:
            for i in range(20):
                self.record(event_id=f"mp-{i}", body=f"Body {i}")
                self.db.commit()
            self.assertTrue(parent.poll(10), "Read-only WAL worker did not finish in time")
            status, write_rejected, max_count = parent.recv()
            self.assertEqual(status, "ok")
            self.assertTrue(write_rejected, "Read-only WAL connection must reject writes")
            self.assertGreaterEqual(max_count, 0)
        finally:
            process.join(10)
            parent.close()
            child.close()
        self.assertEqual(self.count(), 20)
        self.assertEqual(self.db.execute("PRAGMA integrity_check").fetchone()[0], "ok")


if __name__ == "__main__":
    unittest.main()
