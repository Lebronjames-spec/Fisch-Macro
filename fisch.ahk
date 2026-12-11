#Requires AutoHotkey v2.0
#SingleInstance Force
CoordMode "Pixel", "Screen"
CoordMode "Mouse", "Screen"
CoordMode "ToolTip", "Screen"
SetKeyDelay 30, 30          ; Roblox often ignores instant key presses
SetWorkingDir A_ScriptDir

; ============================================================================
;  FISCH AUTO-FISHING MACRO  (AutoHotkey v2, Windows, 1920x1080)
;
;  HOTKEYS
;    Shift+P  start / stop          Shift+O  quit the script
;    Shift+[  show + copy the color under your mouse
;    Shift+]  check where FishColor is currently found
;    Shift+L  calibration report (are all 3 colors visible right now?)
;
;  SAFETY FEATURES
;    - Only clicks/types while Roblox is the active window (pauses otherwise)
;    - Never leaves the mouse button stuck down
;    - On start, warns (on screen, no popup) if a color is still the default
;      or matches the idle screen (= too common to be reliable)
;    - Detects failures, tries to recover, and STOPS itself if it can't
;    - Stats on screen + a log file (fisch_log.txt next to this script)
; ============================================================================

; ================= SETTINGS =================
RodKey      := "1"        ; hotbar slot of your rod
AutoEquip   := false      ; true = press RodKey once on start (leave false if the rod is already in hand)
CastHoldMs  := 700        ; how long to hold click when casting
PostCatchDelayMs := 800   ; pause after a catch before casting again (raise if casts get ignored)
CastSettleMs := 300       ; pause after releasing the cast before watching for the shake
ReelEndMs    := 700       ; how long the fish must be gone before the reel counts as finished

CalibrationDone := true   ; true = no "not calibrated" popup on start

; Safety
RequireRoblox := true     ; only act while the Roblox window is active
RobloxWins := ["ahk_exe RobloxPlayerBeta.exe", "ahk_exe Windows10Universal.exe"]   ; normal + Microsoft Store versions
FailLimit    := 3         ; this many failed casts in a row triggers a recovery attempt
RecoverLimit := 4         ; this many recoveries in a row with no success stops the macro
MaxRunMinutes := 0        ; 0 = run until stopped, otherwise auto-stop after this many minutes
LogEnabled := true        ; write events to fisch_log.txt

; Shake minigame
ShakeWaitMs := 12000      ; max time to wait for the shake button to first appear
ShakeTimeMs := 8000       ; max time to keep shaking once it appears
ShakeMode  := "nav"       ; "nav" = UI-navigation + Enter, "click" = click the button by color
ShakeColor := 0x1F1A1F    ; color of the shake button (Shift+[ on it) - used to DETECT it in both modes
ShakeTol   := 10          ; color tolerance for the shake button
ShakeL := 380, ShakeT := 180, ShakeR := 1540, ShakeB := 820   ; area where shake buttons can appear
ShakeOffX := 6, ShakeOffY := 6   ; click this far inside the found pixel (click mode)

; Reel minigame
ReelL := 560, ReelT := 860, ReelR := 1360, ReelB := 920   ; region covering the reel bar
ReelTimeoutMs := 40000    ; safety: give up on a single reel after this long
StaticMs      := 2500     ; if the matched "fish" pixel doesn't move for this long, the minigame is over
FishColor := 0x011728     ; color of the fish icon (Shift+[ to read yours)
BarColor  := 0x86EED3     ; color of your control bar
BarColor2 := -1           ; optional 2nd bar color, e.g. how the bar looks when the fish is OUTSIDE it (-1 = not used)
Tol       := 12           ; color tolerance

; Reel control tuning
BarWidth  := 140          ; width of your control bar in pixels (measure it!)
Deadzone  := 8            ; pixels of error to ignore
Gain      := 0.012        ; how hard it corrects per pixel of error (higher = snappier)
HoverFrac := 0.5          ; fraction of time to hold click to keep the bar still
CycleMs   := 30           ; length of one hold/release cycle
DGain     := 0.15         ; damping: slows the correction when the bar is already closing in
LeadMs     := 80          ; aim this many ms ahead of the fish so the bar starts swinging early (0 = off)
FishLostMaxMs := 5000     ; if the bar is visible but the fish can't be found, keep steering toward its last side for up to this long
InvertControl := false    ; set true if the bar moves AWAY from the fish (holding click moves it left)
ReelDebug := false        ; true = show live error/hold values while reeling
; ============================================

DllCall("winmm\timeBeginPeriod", "UInt", 1)   ; makes Sleep accurate to ~1ms
OnExit ExitCleanup

running := false
loopActive := false
startTick := 0
catches := 0
misses := 0
failStreak := 0
recoverStreak := 0

$+p::ToggleMacro()
$+o::ExitApp
$+[::ShowPixel()
$+]::FindFish()
$+l::CalibrationReport()

ExitCleanup(*) {
    Click "Up"
    DllCall("winmm\timeEndPeriod", "UInt", 1)
}

; ---------------------------------------------------------------- helpers
Log(msg) {
    global LogEnabled
    if !LogEnabled
        return
    try FileAppend(FormatTime(, "yyyy-MM-dd HH:mm:ss") "  " msg "`n", A_ScriptDir "\fisch_log.txt")
}

Stats() {
    global startTick, catches, misses
    mins := startTick ? Round((A_TickCount - startTick) / 60000, 1) : 0
    return "Catches: " catches "   Misses: " misses "   Time: " mins " min"
}

; Status text stays on screen so you can always see what the macro is doing
Status(txt := "") {
    if (txt = "") {
        ToolTip()
        return
    }
    ToolTip txt "`n" Stats(), 20, 20
}

GameFocused() {
    global RequireRoblox, RobloxWins
    if !RequireRoblox
        return true
    for w in RobloxWins {
        if WinActive(w)
            return true
    }
    return false
}

; Blocks until Roblox is the active window (or the macro is stopped)
WaitForGame() {
    global running, RobloxWins
    if GameFocused()
        return true
    while running {
        for w in RobloxWins {
            if WinExist(w) {
                WinActivate w
                if WinWaitActive(w, , 2)
                    return true
            }
        }
        Status("Paused: Roblox isn't open or active (check RobloxWins setting)")
        Sleep 1000
    }
    return false
}

; Reel UI counts as "visible" only if BOTH the fish and the bar colors are present.
; This avoids false triggers from one color that happens to match something else.
; Finds the left edge (bx) of the control bar using BarColor, or BarColor2 if that is set.
FindBar(&bx) {
    global ReelL, ReelT, ReelR, ReelB, BarColor, BarColor2, Tol
    if PixelSearch(&x, &y, ReelL, ReelT, ReelR, ReelB, BarColor, Tol) {
        bx := x
        return true
    }
    if (BarColor2 != -1) && PixelSearch(&x, &y, ReelL, ReelT, ReelR, ReelB, BarColor2, Tol) {
        bx := x
        return true
    }
    return false
}

ReelVisible() {
    global ReelL, ReelT, ReelR, ReelB, FishColor, Tol
    if !PixelSearch(&x, &y, ReelL, ReelT, ReelR, ReelB, FishColor, Tol)
        return false
    return FindBar(&bx)
}

; Checks the settings on the idle screen. Returns a warning text ("" = all good).
Preflight() {
    global FishColor, BarColor, ShakeColor, ReelL, ReelT, ReelR, ReelB, Tol
    global ShakeL, ShakeT, ShakeR, ShakeB, ShakeTol
    warn := ""
    if (FishColor = 0x434B5B)
        warn .= "FishColor is still the default placeholder. "
    if PixelSearch(&x, &y, ReelL, ReelT, ReelR, ReelB, FishColor, Tol)
        warn .= "FishColor matches the idle screen (too common). "
    if PixelSearch(&x, &y, ReelL, ReelT, ReelR, ReelB, BarColor, Tol)
        warn .= "BarColor matches the idle screen (too common). "
    if PixelSearch(&x, &y, ShakeL, ShakeT, ShakeR, ShakeB, ShakeColor, ShakeTol)
        warn .= "ShakeColor matches the idle screen (too common). "
    return warn
}

; ---------------------------------------------------------------- hotkey actions
ToggleMacro() {
    global running, CalibrationDone
    if !running && !CalibrationDone {
        r := MsgBox("Colors aren't marked as calibrated (CalibrationDone := false).`n`nStart anyway?", "Fisch macro", "YesNo Icon!")
        if (r != "Yes")
            return
    }
    running := !running
    if running {
        Status("Macro ON")
        SetTimer MainLoop, -10
    } else {
        Status("Macro OFF")
        SetTimer () => Status(), -2000
    }
}

ShowPixel() {
    MouseGetPos &x, &y
    c := PixelGetColor(x, y)
    Status("x=" x " y=" y " color=" c " (copied)")
    A_Clipboard := c
    SetTimer () => Status(), -3000
}

FindFish() {
    global ReelL, ReelT, ReelR, ReelB, FishColor, Tol
    if PixelSearch(&x, &y, ReelL, ReelT, ReelR, ReelB, FishColor, Tol)
        Status("FishColor FOUND at x=" x " y=" y)
    else
        Status("FishColor not found in the reel region")
    SetTimer () => Status(), -4000
}

CalibrationReport() {
    global ReelL, ReelT, ReelR, ReelB, FishColor, BarColor, Tol
    global ShakeL, ShakeT, ShakeR, ShakeB, ShakeColor, ShakeTol
    fishTxt  := PixelSearch(&x1, &y1, ReelL, ReelT, ReelR, ReelB, FishColor, Tol) ? "FOUND" : "not found"
    barTxt   := PixelSearch(&x2, &y2, ReelL, ReelT, ReelR, ReelB, BarColor, Tol) ? "FOUND" : "not found"
    shakeTxt := PixelSearch(&x3, &y3, ShakeL, ShakeT, ShakeR, ShakeB, ShakeColor, ShakeTol) ? "FOUND" : "not found"
    Status("Fish: " fishTxt "   Bar: " barTxt "   Shake button: " shakeTxt)
    SetTimer () => Status(), -5000
}

; ---------------------------------------------------------------- main loop
MainLoop() {
    global running, loopActive, AutoEquip, RodKey, PostCatchDelayMs
    global catches, misses, startTick, MaxRunMinutes
    global failStreak, recoverStreak, FailLimit, RecoverLimit
    if loopActive          ; a loop is already running, don't start a second one
        return
    loopActive := true
    startTick := A_TickCount
    catches := 0
    misses := 0
    failStreak := 0
    recoverStreak := 0
    Log("Started")
    try {
        if !WaitForGame()
            return

        warn := Preflight()
        if (warn != "") {
            Log("Preflight warning: " warn)
            Status("WARNING: " warn "Starting anyway in 5 seconds.")
            Sleep 5000
        }

        if AutoEquip && running {   ; equip ONCE. Pressing the key again would unequip the rod.
            SendEvent RodKey
            Sleep 500
        }
        while running {    ; repeats until you press Shift+P / Shift+O or a safety stop triggers
            if (MaxRunMinutes > 0 && (A_TickCount - startTick) > MaxRunMinutes * 60000) {
                Status("Time limit reached - stopping")
                Log("Time limit reached")
                running := false
                break
            }
            if !WaitForGame()
                break

            Cast()
            if !running
                break
            Shake()
            if !running
                break
            ok := Reel()
            if !running
                break

            if ok {
                catches += 1
                failStreak := 0
                recoverStreak := 0
                Status("Caught fish #" catches)
                Sleep PostCatchDelayMs
            } else {
                misses += 1
                failStreak += 1
                Log("Miss #" misses " (in a row: " failStreak ")")
                if (failStreak >= FailLimit) {
                    failStreak := 0
                    recoverStreak += 1
                    if (recoverStreak > RecoverLimit) {
                        Status("STOPPED: too many failures in a row. Check colors, position and Roblox window.")
                        Log("Stopped: too many failures in a row")
                        running := false
                        SoundBeep 800, 600
                        break
                    }
                    Recover()
                }
            }
        }
    } catch as e {
        Log("Error: " e.Message)
        Status("STOPPED by error: " e.Message)
        running := false
    } finally {
        Click "Up"         ; never leave the mouse button held down when stopping
        Log("Stopped. " Stats())
        loopActive := false
    }
}

; Tries to get unstuck: retract a line that's stuck out, toggle the rod, then carry on
Recover() {
    global RodKey, running
    Status("Recovering after repeated misses...")
    Log("Recovery attempt")
    if !WaitForGame()
        return
    Click "Up"
    Click                  ; one click retracts a line that is stuck out
    Sleep 1500
    if !running
        return
    SendEvent RodKey       ; fixes a rod that got unequipped (a 2nd recovery fixes the opposite case)
    Sleep 800
}

; ---------------------------------------------------------------- step 1: cast
Cast() {
    global CastHoldMs, CastSettleMs
    Status("Step 1: casting")
    Click "Down"
    Sleep CastHoldMs
    Click "Up"
    Sleep CastSettleMs
}

; ---------------------------------------------------------------- step 2: shake
Shake() {
    global running, ShakeWaitMs, ShakeTimeMs, ShakeMode
    global ShakeColor, ShakeTol, ShakeL, ShakeT, ShakeR, ShakeB, ShakeOffX, ShakeOffY

    ; wait until the shake button first appears on screen
    Status("Step 2: waiting for shake button")
    waitStart := A_TickCount
    appeared := false
    while running && (A_TickCount - waitStart < ShakeWaitMs) {
        if !GameFocused()
            return
        if ReelVisible()                   ; reel bar already up, nothing to shake
            return
        if PixelSearch(&sx, &sy, ShakeL, ShakeT, ShakeR, ShakeB, ShakeColor, ShakeTol) {
            appeared := true
            break
        }
        Sleep 15
    }
    if !running
        return
    if !appeared {
        Status("Shake button never appeared - check ShakeColor / region")
        Log("Shake button never appeared")
        return
    }

    ; shake as soon as it showed up
    start := A_TickCount
    if (ShakeMode = "click") {
        Status("Step 2: shaking (click mode)")
        while running && (A_TickCount - start < ShakeTimeMs) {
            if !GameFocused()
                return
            if ReelVisible()
                break
            if PixelSearch(&sx, &sy, ShakeL, ShakeT, ShakeR, ShakeB, ShakeColor, ShakeTol) {
                MouseMove sx + ShakeOffX, sy + ShakeOffY
                Click
            }
            Sleep 20
        }
    } else {
        SendEvent "\"              ; toggle UI navigation
        Sleep 100
        Status("Step 2: shaking (nav mode)")
        while running && (A_TickCount - start < ShakeTimeMs) {
            if !GameFocused()
                break
            if ReelVisible()
                break
            SendEvent "{Enter}"
            Sleep 30
        }
        if GameFocused()
            SendEvent "\"          ; toggle navigation back off
    }
}

; ---------------------------------------------------------------- step 3: reel
; Returns true if it actually tracked a moving fish (i.e. a real minigame happened)
Reel() {
    global running, ReelL, ReelT, ReelR, ReelB, FishColor, BarColor, Tol, ReelTimeoutMs, StaticMs, ReelEndMs
    global BarWidth, Deadzone, Gain, HoverFrac, CycleMs, DGain, InvertControl, ReelDebug, FishLostMaxMs, LeadMs
    held := false, vFish := 0, prevFx := 0, prevFxT := 0
    lostSince := 0, fishLostSince := 0
    lastBarCenter := (ReelL + ReelR) / 2    ; best guess until the bar is actually seen
    lastErr := 0, lastT := 0, dbgT := 0
    lastFx := -999, lastMoveT := A_TickCount
    moveCount := 0
    reelStart := A_TickCount
    Status("Step 3: reeling")
    while running {
        if !GameFocused()
            break
        if (A_TickCount - reelStart > ReelTimeoutMs) {   ; safety so it can never get stuck here
            Status("Reel timed out - check FishColor")
            Log("Reel timed out")
            break
        }
        fishFound := PixelSearch(&fx, &fy, ReelL, ReelT, ReelR, ReelB, FishColor, Tol)
        if !fishFound {
            if !fishLostSince
                fishLostSince := A_TickCount
            if FindBar(&bx) {
                ; the bar is still on screen, so the minigame is still running even though
                ; the fish can't be found (e.g. far right). Keep steering toward where it was last seen.
                lostSince := 0
                if (A_TickCount - fishLostSince > FishLostMaxMs) {
                    Status("Fish not found for a long time - ending reel (check FishColor / ReelR)")
                    Log("Fish lost while bar visible - ended reel")
                    break
                }
                if (lastErr > 0) {
                    Click "Down"
                    held := true
                } else {
                    Click "Up"
                    held := false
                }
                Sleep 10
                continue
            }
            ; neither fish nor bar: the minigame is over once this lasts long enough
            if !lostSince
                lostSince := A_TickCount
            if A_TickCount - lostSince > ReelEndMs
                break
            Click "Up"
            held := false
            Sleep 10
            continue
        }
        fishLostSince := 0
        lostSince := 0

        ; a real fish keeps moving. A match that sits still is a false match on something static.
        if Abs(fx - lastFx) > 2 {
            lastFx := fx
            lastMoveT := A_TickCount
            moveCount += 1
        } else if (A_TickCount - lastMoveT > StaticMs) {
            Status("Fish pixel not moving - assuming reel is over (check FishColor)")
            Log("Fish pixel static - ended reel")
            break
        }

        ; where is the bar? If it can't be seen (it may change color when the fish is outside it),
        ; keep using its last known position so we still know which way to steer.
        if FindBar(&bx)
            lastBarCenter := bx + BarWidth / 2

        ; how fast the fish is moving (px per ms, smoothed), so we can aim where it is heading
        now := A_TickCount
        if (prevFxT && now > prevFxT)
            vFish := 0.6 * vFish + 0.4 * ((fx - prevFx) / (now - prevFxT))
        prevFx := fx
        prevFxT := now
        target := fx + vFish * LeadMs

        err := target - lastBarCenter
        if InvertControl
            err := -err

        ; how fast the error is changing (px per ms), used to damp overshoot
        dErr := (lastT && now > lastT) ? (err - lastErr) / (now - lastT) : 0
        lastErr := err
        lastT := now

        ; fraction of this cycle to hold click: 0 = release, 1 = hold
        if Abs(err) <= Deadzone
            frac := HoverFrac + dErr * DGain
        else
            frac := HoverFrac + err * Gain + dErr * DGain
        frac := Max(0, Min(1, frac))

        if ReelDebug && (now - dbgT > 100) {
            Status("Step 3: reeling  err=" Round(err) "  hold=" Round(frac * 100) "%")
            dbgT := now
        }

        if (frac >= 0.97) {
            ; big correction to the right: hold continuously (no brief releases)
            if !held {
                Click "Down"
                held := true
            }
            Sleep CycleMs
        } else if (frac <= 0.03) {
            ; big correction to the left: stay released
            if held {
                Click "Up"
                held := false
            }
            Sleep CycleMs
        } else {
            ; fine control: pulse the click for part of each cycle
            holdMs := Round(frac * CycleMs)
            Click "Down"
            Sleep holdMs
            Click "Up"
            held := false
            if (CycleMs - holdMs) > 0
                Sleep CycleMs - holdMs
        }
    }
    Click "Up"
    return moveCount >= 3
}
