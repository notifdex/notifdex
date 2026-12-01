-------------------------- MODULE WindowChrome --------------------------
EXTENDS Naturals

CONSTANTS Modes, PrimaryModes, LibraryModes, SystemModes, Screens, MaxTitlebarHeight

WidthClasses == {"wide", "compact"}
WindowOwners == {"appkit_window_controller", "swiftui_window_scene"}
ToolbarOwners == {"appkit_toolbar", "swiftui_toolbar", "manual_view", "both"}
TitlebarHitTargets == {"native_theme_frame", "swiftui_hosting_view"}
ToolbarStyles == {"unifiedCompact", "unified"}
DoubleClickPrefs == {"maximize", "minimize", "none"}

VARIABLES widthClass, activeMode, sidebarCollapsed,
          windowOwner, toolbarOwner, titlebarHitTarget, toolbarStyle,
          brandInToolbar, brandPillHidden,
          statusInSidebarFooter, appearanceInSidebarFooter,
          statusInCompactHeader, appearanceInCompactHeader,
          statusPopoverOpen, appearancePopoverOpen,
          doubleClickPref, zoomed, hasRestoreFrame, minimized,
          screen, dragging, draggedSinceMouseDown,
          chromeApplied, desiredTransparent, appliedTransparent,
          pendingChromeSync, chromeMutatedDuringDrag,
          action

vars == <<widthClass, activeMode, sidebarCollapsed,
          windowOwner, toolbarOwner, titlebarHitTarget, toolbarStyle,
          brandInToolbar, brandPillHidden,
          statusInSidebarFooter, appearanceInSidebarFooter,
          statusInCompactHeader, appearanceInCompactHeader,
          statusPopoverOpen, appearancePopoverOpen,
          doubleClickPref, zoomed, hasRestoreFrame, minimized,
          screen, dragging, draggedSinceMouseDown,
          chromeApplied, desiredTransparent, appliedTransparent,
          pendingChromeSync, chromeMutatedDuringDrag,
          action>>

TitlebarHeight ==
    CASE toolbarOwner = "both" -> 104
      [] toolbarStyle = "unifiedCompact" -> 38
      [] OTHER -> 52

ControlsOccluded ==
    toolbarOwner = "both"

BrandVisible ==
    brandInToolbar /\ ~ControlsOccluded

ShowsSidebar ==
    widthClass = "wide" /\ ~sidebarCollapsed

ShowsCompactPicker ==
    ~ShowsSidebar

StatusReachable ==
    IF ShowsSidebar THEN statusInSidebarFooter ELSE statusInCompactHeader

AppearanceReachable ==
    IF ShowsSidebar THEN appearanceInSidebarFooter ELSE appearanceInCompactHeader

ShowsMainPanelHeading ==
    FALSE

SidebarSectionsPartitionModes ==
    /\ PrimaryModes \cup LibraryModes \cup SystemModes = Modes
    /\ PrimaryModes \cap LibraryModes = {}
    /\ PrimaryModes \cap SystemModes = {}
    /\ LibraryModes \cap SystemModes = {}

Init ==
    /\ widthClass = "wide"
    /\ activeMode \in PrimaryModes
    /\ sidebarCollapsed = FALSE
    /\ windowOwner = "appkit_window_controller"
    /\ toolbarOwner = "appkit_toolbar"
    /\ titlebarHitTarget = "native_theme_frame"
    /\ toolbarStyle = "unifiedCompact"
    /\ brandInToolbar = TRUE
    /\ brandPillHidden = TRUE
    /\ statusInSidebarFooter = TRUE
    /\ appearanceInSidebarFooter = TRUE
    /\ statusInCompactHeader = TRUE
    /\ appearanceInCompactHeader = TRUE
    /\ statusPopoverOpen = FALSE
    /\ appearancePopoverOpen = FALSE
    /\ doubleClickPref \in DoubleClickPrefs
    /\ zoomed = FALSE
    /\ hasRestoreFrame = FALSE
    /\ minimized = FALSE
    /\ screen \in Screens
    /\ dragging = FALSE
    /\ draggedSinceMouseDown = FALSE
    /\ chromeApplied = TRUE
    /\ desiredTransparent = TRUE
    /\ appliedTransparent = TRUE
    /\ pendingChromeSync = FALSE
    /\ chromeMutatedDuringDrag = FALSE
    /\ action = "init"

ResizeWindow(w) ==
    /\ ~dragging
    /\ w \in WidthClasses
    /\ widthClass' = w
    /\ zoomed' = FALSE
    /\ hasRestoreFrame' = FALSE
    /\ action' = "resize"
    /\ UNCHANGED <<activeMode, sidebarCollapsed, windowOwner, toolbarOwner, titlebarHitTarget, toolbarStyle, brandInToolbar, brandPillHidden,
                   statusInSidebarFooter, appearanceInSidebarFooter,
                   statusInCompactHeader, appearanceInCompactHeader,
                   statusPopoverOpen, appearancePopoverOpen,
                   doubleClickPref, minimized,
                   screen, dragging, draggedSinceMouseDown,
                   chromeApplied, desiredTransparent, appliedTransparent,
                   pendingChromeSync, chromeMutatedDuringDrag>>

SelectMode(m) ==
    /\ m \in Modes
    /\ activeMode' = m
    /\ action' = "select_mode"
    /\ UNCHANGED <<widthClass, sidebarCollapsed, windowOwner, toolbarOwner, titlebarHitTarget, toolbarStyle, brandInToolbar, brandPillHidden,
                   statusInSidebarFooter, appearanceInSidebarFooter,
                   statusInCompactHeader, appearanceInCompactHeader,
                   statusPopoverOpen, appearancePopoverOpen,
                   doubleClickPref, zoomed, hasRestoreFrame, minimized,
                   screen, dragging, draggedSinceMouseDown,
                   chromeApplied, desiredTransparent, appliedTransparent,
                   pendingChromeSync, chromeMutatedDuringDrag>>

ToggleStatusPopover ==
    /\ StatusReachable
    /\ statusPopoverOpen' = ~statusPopoverOpen
    /\ appearancePopoverOpen' = IF statusPopoverOpen' THEN FALSE ELSE appearancePopoverOpen
    /\ action' = "toggle_status"
    /\ UNCHANGED <<widthClass, activeMode, sidebarCollapsed, windowOwner, toolbarOwner, titlebarHitTarget, toolbarStyle, brandInToolbar, brandPillHidden,
                   statusInSidebarFooter, appearanceInSidebarFooter,
                   statusInCompactHeader, appearanceInCompactHeader,
                   doubleClickPref, zoomed, hasRestoreFrame, minimized,
                   screen, dragging, draggedSinceMouseDown,
                   chromeApplied, desiredTransparent, appliedTransparent,
                   pendingChromeSync, chromeMutatedDuringDrag>>

ToggleAppearancePopover ==
    /\ AppearanceReachable
    /\ appearancePopoverOpen' = ~appearancePopoverOpen
    /\ statusPopoverOpen' = IF appearancePopoverOpen' THEN FALSE ELSE statusPopoverOpen
    /\ action' = "toggle_appearance"
    /\ UNCHANGED <<widthClass, activeMode, sidebarCollapsed, windowOwner, toolbarOwner, titlebarHitTarget, toolbarStyle, brandInToolbar, brandPillHidden,
                   statusInSidebarFooter, appearanceInSidebarFooter,
                   statusInCompactHeader, appearanceInCompactHeader,
                   doubleClickPref, zoomed, hasRestoreFrame, minimized,
                   screen, dragging, draggedSinceMouseDown,
                   chromeApplied, desiredTransparent, appliedTransparent,
                   pendingChromeSync, chromeMutatedDuringDrag>>

BeginWindowDrag ==
    /\ ~minimized
    /\ ~dragging
    /\ dragging' = TRUE
    /\ draggedSinceMouseDown' = FALSE
    /\ action' = "begin_drag"
    /\ UNCHANGED <<widthClass, activeMode, sidebarCollapsed, windowOwner, toolbarOwner, titlebarHitTarget, toolbarStyle, brandInToolbar, brandPillHidden,
                   statusInSidebarFooter, appearanceInSidebarFooter,
                   statusInCompactHeader, appearanceInCompactHeader,
                   statusPopoverOpen, appearancePopoverOpen,
                   doubleClickPref, zoomed, hasRestoreFrame, minimized,
                   screen, chromeApplied, desiredTransparent, appliedTransparent,
                   pendingChromeSync, chromeMutatedDuringDrag>>

MoveAcrossMonitor(s) ==
    /\ dragging
    /\ s \in Screens
    /\ screen' = s
    /\ draggedSinceMouseDown' = TRUE
    /\ action' = "move_across_monitor"
    /\ UNCHANGED <<widthClass, activeMode, sidebarCollapsed, windowOwner, toolbarOwner, titlebarHitTarget, toolbarStyle, brandInToolbar, brandPillHidden,
                   statusInSidebarFooter, appearanceInSidebarFooter,
                   statusInCompactHeader, appearanceInCompactHeader,
                   statusPopoverOpen, appearancePopoverOpen,
                   doubleClickPref, zoomed, hasRestoreFrame, minimized,
                   dragging, chromeApplied, desiredTransparent, appliedTransparent,
                   pendingChromeSync, chromeMutatedDuringDrag>>

ChangeTransparency(t) ==
    /\ t \in BOOLEAN
    /\ t # desiredTransparent
    /\ desiredTransparent' = t
    /\ IF dragging
          THEN /\ appliedTransparent' = appliedTransparent
               /\ pendingChromeSync' = (t # appliedTransparent)
          ELSE /\ appliedTransparent' = t
               /\ pendingChromeSync' = FALSE
    /\ action' = "change_transparency"
    /\ UNCHANGED <<widthClass, activeMode, sidebarCollapsed, windowOwner, toolbarOwner, titlebarHitTarget, toolbarStyle, brandInToolbar, brandPillHidden,
                   statusInSidebarFooter, appearanceInSidebarFooter,
                   statusInCompactHeader, appearanceInCompactHeader,
                   statusPopoverOpen, appearancePopoverOpen,
                   doubleClickPref, zoomed, hasRestoreFrame, minimized,
                   screen, dragging, draggedSinceMouseDown,
                   chromeApplied, chromeMutatedDuringDrag>>

SwiftUIUpdateTick ==
    /\ IF dragging
          THEN /\ appliedTransparent' = appliedTransparent
               /\ pendingChromeSync' = (desiredTransparent # appliedTransparent)
               /\ chromeMutatedDuringDrag' = chromeMutatedDuringDrag
          ELSE /\ appliedTransparent' = desiredTransparent
               /\ pendingChromeSync' = FALSE
               /\ chromeMutatedDuringDrag' = chromeMutatedDuringDrag
    /\ action' = "swiftui_update_tick"
    /\ UNCHANGED <<widthClass, activeMode, sidebarCollapsed, windowOwner, toolbarOwner, titlebarHitTarget, toolbarStyle, brandInToolbar, brandPillHidden,
                   statusInSidebarFooter, appearanceInSidebarFooter,
                   statusInCompactHeader, appearanceInCompactHeader,
                   statusPopoverOpen, appearancePopoverOpen,
                   doubleClickPref, zoomed, hasRestoreFrame, minimized,
                   screen, dragging, draggedSinceMouseDown,
                   chromeApplied, desiredTransparent>>

EndWindowDrag ==
    /\ dragging
    /\ dragging' = FALSE
    /\ draggedSinceMouseDown' = FALSE
    /\ appliedTransparent' = desiredTransparent
    /\ pendingChromeSync' = FALSE
    /\ action' = "end_drag"
    /\ UNCHANGED <<widthClass, activeMode, sidebarCollapsed, windowOwner, toolbarOwner, titlebarHitTarget, toolbarStyle, brandInToolbar, brandPillHidden,
                   statusInSidebarFooter, appearanceInSidebarFooter,
                   statusInCompactHeader, appearanceInCompactHeader,
                   statusPopoverOpen, appearancePopoverOpen,
                   doubleClickPref, zoomed, hasRestoreFrame, minimized,
                   screen, chromeApplied, desiredTransparent, chromeMutatedDuringDrag>>

DoubleClickEmptyTitlebar ==
    /\ ~ControlsOccluded
    /\ ~minimized
    /\ ~dragging
    /\ ~draggedSinceMouseDown
    /\ IF doubleClickPref = "maximize"
          THEN IF zoomed /\ hasRestoreFrame
                  THEN /\ zoomed' = FALSE
                       /\ hasRestoreFrame' = FALSE
                  ELSE /\ zoomed' = TRUE
                       /\ hasRestoreFrame' = TRUE
          ELSE /\ zoomed' = zoomed
               /\ hasRestoreFrame' = hasRestoreFrame
    /\ minimized' = IF doubleClickPref = "minimize" THEN TRUE ELSE minimized
    /\ action' = "double_click_empty_titlebar"
    /\ UNCHANGED <<widthClass, activeMode, sidebarCollapsed, windowOwner, toolbarOwner, titlebarHitTarget, toolbarStyle, brandInToolbar, brandPillHidden,
                   statusInSidebarFooter, appearanceInSidebarFooter,
                   statusInCompactHeader, appearanceInCompactHeader,
                   statusPopoverOpen, appearancePopoverOpen, doubleClickPref,
                   screen, dragging, draggedSinceMouseDown,
                   chromeApplied, desiredTransparent, appliedTransparent,
                   pendingChromeSync, chromeMutatedDuringDrag>>

DoubleClickTitlebarControl ==
    /\ ~minimized
    /\ action' = "double_click_control"
    /\ UNCHANGED <<widthClass, activeMode, sidebarCollapsed, windowOwner, toolbarOwner, titlebarHitTarget, toolbarStyle, brandInToolbar, brandPillHidden,
                   statusInSidebarFooter, appearanceInSidebarFooter,
                   statusInCompactHeader, appearanceInCompactHeader,
                   statusPopoverOpen, appearancePopoverOpen,
                   doubleClickPref, zoomed, hasRestoreFrame, minimized,
                   screen, dragging, draggedSinceMouseDown,
                   chromeApplied, desiredTransparent, appliedTransparent,
                   pendingChromeSync, chromeMutatedDuringDrag>>

Deminiaturize ==
    /\ minimized
    /\ minimized' = FALSE
    /\ action' = "deminiaturize"
    /\ UNCHANGED <<widthClass, activeMode, sidebarCollapsed, windowOwner, toolbarOwner, titlebarHitTarget, toolbarStyle, brandInToolbar, brandPillHidden,
                   statusInSidebarFooter, appearanceInSidebarFooter,
                   statusInCompactHeader, appearanceInCompactHeader,
                   statusPopoverOpen, appearancePopoverOpen,
                   doubleClickPref, zoomed, hasRestoreFrame,
                   screen, dragging, draggedSinceMouseDown,
                   chromeApplied, desiredTransparent, appliedTransparent,
                   pendingChromeSync, chromeMutatedDuringDrag>>

ToggleSidebar ==
    /\ ~dragging
    /\ sidebarCollapsed' = ~sidebarCollapsed
    /\ action' = "toggle_sidebar"
    /\ UNCHANGED <<widthClass, activeMode, windowOwner, toolbarOwner, titlebarHitTarget, toolbarStyle, brandInToolbar, brandPillHidden,
                   statusInSidebarFooter, appearanceInSidebarFooter,
                   statusInCompactHeader, appearanceInCompactHeader,
                   statusPopoverOpen, appearancePopoverOpen,
                   doubleClickPref, zoomed, hasRestoreFrame, minimized,
                   screen, dragging, draggedSinceMouseDown,
                   chromeApplied, desiredTransparent, appliedTransparent,
                   pendingChromeSync, chromeMutatedDuringDrag>>

Next ==
    \/ \E w \in WidthClasses : ResizeWindow(w)
    \/ \E m \in Modes : SelectMode(m)
    \/ ToggleSidebar
    \/ ToggleStatusPopover
    \/ ToggleAppearancePopover
    \/ BeginWindowDrag
    \/ \E s \in Screens : MoveAcrossMonitor(s)
    \/ \E t \in BOOLEAN : ChangeTransparency(t)
    \/ SwiftUIUpdateTick
    \/ EndWindowDrag
    \/ DoubleClickEmptyTitlebar
    \/ DoubleClickTitlebarControl
    \/ Deminiaturize

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ widthClass \in WidthClasses
    /\ activeMode \in Modes
    /\ sidebarCollapsed \in BOOLEAN
    /\ windowOwner \in WindowOwners
    /\ toolbarOwner \in ToolbarOwners
    /\ titlebarHitTarget \in TitlebarHitTargets
    /\ toolbarStyle \in ToolbarStyles
    /\ brandInToolbar \in BOOLEAN
    /\ brandPillHidden \in BOOLEAN
    /\ statusInSidebarFooter \in BOOLEAN
    /\ appearanceInSidebarFooter \in BOOLEAN
    /\ statusInCompactHeader \in BOOLEAN
    /\ appearanceInCompactHeader \in BOOLEAN
    /\ statusPopoverOpen \in BOOLEAN
    /\ appearancePopoverOpen \in BOOLEAN
    /\ doubleClickPref \in DoubleClickPrefs
    /\ zoomed \in BOOLEAN
    /\ hasRestoreFrame \in BOOLEAN
    /\ minimized \in BOOLEAN
    /\ screen \in Screens
    /\ dragging \in BOOLEAN
    /\ draggedSinceMouseDown \in BOOLEAN
    /\ chromeApplied \in BOOLEAN
    /\ desiredTransparent \in BOOLEAN
    /\ appliedTransparent \in BOOLEAN
    /\ pendingChromeSync \in BOOLEAN
    /\ chromeMutatedDuringDrag \in BOOLEAN

NativeAppKitWindowOwnership ==
    /\ windowOwner = "appkit_window_controller"
    /\ titlebarHitTarget = "native_theme_frame"

SingleTitlebarOwner ==
    toolbarOwner = "appkit_toolbar"

TitlebarHeightBounded ==
    TitlebarHeight <= MaxTitlebarHeight

BrandAlwaysVisibleInTitlebar ==
    BrandVisible

NoBrandToolbarBubble ==
    brandPillHidden

GlobalControlsAlwaysReachable ==
    StatusReachable /\ AppearanceReachable

AtMostOneToolbarPopoverOpen ==
    ~(statusPopoverOpen /\ appearancePopoverOpen)

SidebarCompleteAndDisjoint ==
    SidebarSectionsPartitionModes

ActiveModeAlwaysIndicated ==
    ShowsSidebar \/ ShowsCompactPicker

NoDuplicateActiveModeHeading ==
    ~(ShowsSidebar /\ ShowsMainPanelHeading)

NoWindowChromeMutationDuringDrag ==
    ~chromeMutatedDuringDrag

PendingChromeSyncFlushedWhenIdle ==
    (~dragging /\ chromeApplied) => (appliedTransparent = desiredTransparent /\ ~pendingChromeSync)

RestoreFrameMatchesZoomed ==
    hasRestoreFrame <=> zoomed

DoubleClickTitlebarBehavior == [][
    /\ (action' = "double_click_empty_titlebar" /\ doubleClickPref = "maximize") => (zoomed' # zoomed /\ hasRestoreFrame' = zoomed' /\ minimized' = minimized)
    /\ (action' = "double_click_empty_titlebar" /\ doubleClickPref = "minimize") => (minimized' = TRUE /\ zoomed' = zoomed /\ hasRestoreFrame' = hasRestoreFrame)
    /\ (action' = "double_click_empty_titlebar" /\ doubleClickPref = "none") => (zoomed' = zoomed /\ hasRestoreFrame' = hasRestoreFrame /\ minimized' = minimized)
    /\ (action' = "resize") => (~zoomed' /\ ~hasRestoreFrame')
    /\ (action' = "double_click_control") => (zoomed' = zoomed /\ hasRestoreFrame' = hasRestoreFrame /\ minimized' = minimized)
    /\ (action' = "end_drag") => (zoomed' = zoomed /\ hasRestoreFrame' = hasRestoreFrame /\ minimized' = minimized)
    /\ (action' = "move_across_monitor") => (appliedTransparent' = appliedTransparent /\ zoomed' = zoomed /\ hasRestoreFrame' = hasRestoreFrame /\ minimized' = minimized)
    ]_vars
=============================================================================
