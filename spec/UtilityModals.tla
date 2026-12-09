-------------------------- MODULE UtilityModals --------------------------
EXTENDS Naturals

CONSTANTS WorkspaceModes, UtilityModals, SettingsTabs

WidthClasses == {"wide", "compact"}
AlertSelections == {"none", "alert_1"}
ModalStates == UtilityModals \cup {"none"}

VARIABLES widthClass, activeMode, selectedAlert,
          activeModal, settingsTab, statusPopoverOpen, appearancePopoverOpen,
          storageSheetOpen, action

vars == <<widthClass, activeMode, selectedAlert,
          activeModal, settingsTab, statusPopoverOpen, appearancePopoverOpen,
          storageSheetOpen, action>>

FloatingSurfaceCount ==
    (IF activeModal # "none" THEN 1 ELSE 0)
    + (IF statusPopoverOpen THEN 1 ELSE 0)
    + (IF appearancePopoverOpen THEN 1 ELSE 0)

Init ==
    /\ widthClass = "wide"
    /\ activeMode \in WorkspaceModes
    /\ selectedAlert = "none"
    /\ activeModal = "none"
    /\ settingsTab = "recovery"
    /\ statusPopoverOpen = FALSE
    /\ appearancePopoverOpen = FALSE
    /\ storageSheetOpen = FALSE
    /\ action = "init"

ResizeWindow(w) ==
    /\ w \in WidthClasses
    /\ w # widthClass
    /\ widthClass' = w
    /\ action' = "resize"
    /\ UNCHANGED <<activeMode, selectedAlert, activeModal, settingsTab, statusPopoverOpen, appearancePopoverOpen, storageSheetOpen>>

SelectWorkspaceMode(m) ==
    /\ m \in WorkspaceModes
    /\ activeMode' = m
    /\ selectedAlert' = "none"
    /\ activeModal' = "none"
    /\ storageSheetOpen' = FALSE
    /\ action' = "select_mode"
    /\ UNCHANGED <<widthClass, settingsTab, statusPopoverOpen, appearancePopoverOpen>>

SelectAlert(a) ==
    /\ a \in AlertSelections
    /\ activeModal = "none"
    /\ selectedAlert' = a
    /\ action' = "select_alert"
    /\ UNCHANGED <<widthClass, activeMode, activeModal, settingsTab, statusPopoverOpen, appearancePopoverOpen, storageSheetOpen>>

OpenModal(k) ==
    /\ k \in UtilityModals
    /\ activeModal' = k
    /\ statusPopoverOpen' = FALSE
    /\ appearancePopoverOpen' = FALSE
    /\ storageSheetOpen' = IF k = "settings" /\ settingsTab = "storage" THEN storageSheetOpen ELSE FALSE
    /\ action' = "open_modal"
    /\ UNCHANGED <<widthClass, activeMode, selectedAlert, settingsTab>>

ToggleModal(k) ==
    /\ k \in UtilityModals
    /\ IF activeModal = k
          THEN /\ activeModal' = "none"
               /\ storageSheetOpen' = FALSE
               /\ UNCHANGED <<statusPopoverOpen, appearancePopoverOpen>>
          ELSE /\ activeModal' = k
               /\ statusPopoverOpen' = FALSE
               /\ appearancePopoverOpen' = FALSE
               /\ storageSheetOpen' = FALSE
    /\ action' = "toggle_modal"
    /\ UNCHANGED <<widthClass, activeMode, selectedAlert, settingsTab>>

SelectSettingsTab(t) ==
    /\ activeModal = "settings"
    /\ t \in SettingsTabs
    /\ settingsTab' = t
    /\ storageSheetOpen' = IF t = "storage" THEN storageSheetOpen ELSE FALSE
    /\ action' = "select_settings_tab"
    /\ UNCHANGED <<widthClass, activeMode, selectedAlert, activeModal, statusPopoverOpen, appearancePopoverOpen>>

DismissModal ==
    /\ activeModal # "none"
    /\ activeModal' = "none"
    /\ storageSheetOpen' = FALSE
    /\ action' = "dismiss_modal"
    /\ UNCHANGED <<widthClass, activeMode, selectedAlert, settingsTab, statusPopoverOpen, appearancePopoverOpen>>

OpenStorageCleanupSheet ==
    /\ activeModal = "settings"
    /\ settingsTab = "storage"
    /\ ~storageSheetOpen
    /\ storageSheetOpen' = TRUE
    /\ action' = "open_storage_sheet"
    /\ UNCHANGED <<widthClass, activeMode, selectedAlert, activeModal, settingsTab, statusPopoverOpen, appearancePopoverOpen>>

CloseStorageCleanupSheet ==
    /\ storageSheetOpen
    /\ storageSheetOpen' = FALSE
    /\ action' = "close_storage_sheet"
    /\ UNCHANGED <<widthClass, activeMode, selectedAlert, activeModal, settingsTab, statusPopoverOpen, appearancePopoverOpen>>

ToggleStatusPopover ==
    /\ statusPopoverOpen' = ~statusPopoverOpen
    /\ IF statusPopoverOpen'
          THEN /\ appearancePopoverOpen' = FALSE
               /\ activeModal' = "none"
               /\ storageSheetOpen' = FALSE
          ELSE UNCHANGED <<appearancePopoverOpen, activeModal, storageSheetOpen>>
    /\ action' = "toggle_status"
    /\ UNCHANGED <<widthClass, activeMode, selectedAlert, settingsTab>>

ToggleAppearancePopover ==
    /\ appearancePopoverOpen' = ~appearancePopoverOpen
    /\ IF appearancePopoverOpen'
          THEN /\ statusPopoverOpen' = FALSE
               /\ activeModal' = "none"
               /\ storageSheetOpen' = FALSE
          ELSE UNCHANGED <<statusPopoverOpen, activeModal, storageSheetOpen>>
    /\ action' = "toggle_appearance"
    /\ UNCHANGED <<widthClass, activeMode, selectedAlert, settingsTab>>

Next ==
    \/ \E w \in WidthClasses : ResizeWindow(w)
    \/ \E m \in WorkspaceModes : SelectWorkspaceMode(m)
    \/ \E a \in AlertSelections : SelectAlert(a)
    \/ \E k \in UtilityModals : OpenModal(k)
    \/ \E k \in UtilityModals : ToggleModal(k)
    \/ \E t \in SettingsTabs : SelectSettingsTab(t)
    \/ DismissModal
    \/ OpenStorageCleanupSheet
    \/ CloseStorageCleanupSheet
    \/ ToggleStatusPopover
    \/ ToggleAppearancePopover

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ widthClass \in WidthClasses
    /\ activeMode \in WorkspaceModes
    /\ selectedAlert \in AlertSelections
    /\ activeModal \in ModalStates
    /\ settingsTab \in SettingsTabs
    /\ statusPopoverOpen \in BOOLEAN
    /\ appearancePopoverOpen \in BOOLEAN
    /\ storageSheetOpen \in BOOLEAN

WorkspaceModeNeverUtility ==
    activeMode \notin UtilityModals

AtMostOneFloatingSurfaceOpen ==
    FloatingSurfaceCount <= 1

StorageSheetRequiresSettingsStorageTab ==
    storageSheetOpen => (activeModal = "settings" /\ settingsTab = "storage")

ModalActionsPreserveWorkspaceContext == [][
    (action' \in {"open_modal", "toggle_modal", "select_settings_tab", "dismiss_modal", "open_storage_sheet", "close_storage_sheet"})
        => (activeMode' = activeMode /\ selectedAlert' = selectedAlert)
    ]_vars
=============================================================================
