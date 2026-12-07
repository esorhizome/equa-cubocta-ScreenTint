# =====================================================================
#  ScreenTint.ps1  (v2.4) -  a personal full-screen color filter for Windows
#  (c) 2026 Sarah Clemencia Gomes (esorhizome) - CC BY 4.0 (creativecommons.org/licenses/by/4.0)
# =====================================================================
#  What this program does, in full:
#    1. Draws one borderless, click-through, always-on-top colored
#       window over each monitor (the "tint" veil).
#    2. NEW in v2: additionally lowers the display's blue/green output
#       through the graphics gamma table - the same mechanism Night
#       Light and f.lux use. Unlike a veil, this genuinely reduces
#       blue light and keeps blacks black. Restored on exit.
#    3. Shows a tray icon with a settings panel: five color presets,
#       a custom color, a tint slider, a blue-light slider, on/off,
#       a day/night schedule, and a start-with-Windows box.
#    4. Remembers your choices in "settings.json" next to this file.
#    5. Keeps the veil visible: about twice a second a small "guard"
#       checks that no other app's window has slid on top of it and
#       that Windows hasn't hidden ("cloaked") it - and quietly fixes
#       either. (This replaces turning "Filter on" off and on.)
#    6. The settings panel can be dark: match Windows, always dark,
#       always light, or light during the day hours / dark at night.
#    7. NEW in v2.2: the panel (titled "cubocta-ScreenTint") has a very
#       dim wireframe cuboctahedron turning slowly behind it - about one
#       turn a minute. It stays still if Windows' "Show animations" is
#       off, and is left out in high contrast.
#    8. NEW in v2.3: heals itself. When Windows announces a charger
#       plug/unplug, wake, unlock or display change, the veil is repaired
#       in place, then swapped for fresh windows a few seconds later
#       (seamlessly), and the blue cut is re-applied; the blue cut is
#       also checked every 2 s. The veil
#       ignores "peek" and has no fade animation, so switching tasks
#       can't wink it out.
#    9. NEW in v2.4: repairs keep coming for 20 s after a charger plug
#       (drivers can reset things late), a 2-second upkeep fixes damage
#       the guard can't see, the panel theme picker is drawn by the app
#       itself (no more blinking), and an optional diagnostics log
#       (tray > Diagnostics log) records what happened, for fixing.
#
#  What it deliberately does NOT do:
#    - It never reads your screen. It only draws over it and adjusts
#      the gamma table. (No screen-reading code exists in this file.)
#    - It never touches the network. There is no networking code of
#      any kind here - you can verify with Ctrl+F (see README).
#    - It never logs keys. The only keyboard code is RegisterHotKey,
#      which asks Windows to deliver your three chosen shortcuts
#      and nothing else.
#    - It needs no administrator rights. Its only registry write is
#      one autostart entry for your own user account, created only if
#      you tick "Start with Windows" (removed when you untick).
#
#  Hotkeys (change them in settings.json, "hotkeys" section):
#      toggle = Ctrl+Shift+F9      filter on/off
#      up     = Ctrl+Shift+F12     tint intensity +5%
#      down   = Ctrl+Shift+F11     tint intensity -5%
#  Format: modifiers Ctrl / Alt / Shift / Win joined with "+", then one
#  key: A-Z, 0-9, F1-F24, Home, End, PgUp, PgDn, Up, Down, Left, Right,
#  Space, Tab, Ins, Del, Pause. "none" disables a hotkey. Use the tray
#  menu's "Reload settings.json" after editing.
#
#  Panel too small? Set "panelFontSize" in settings.json (7-24) and
#  reload - the whole panel scales with it.
#
#  Run it with "Start ScreenTint.cmd" (same folder), or:
#    powershell -NoProfile -Sta -ExecutionPolicy Bypass -File ScreenTint.ps1
# =====================================================================

Set-StrictMode -Off
$ErrorActionPreference = 'Stop'

# --- Editable defaults -----------------------------------------------
$Presets = @(
    @{ name = 'Pale yellow'; hex = '#F7F3C2' },
    @{ name = 'Yellow';      hex = '#F5C21B' },
    @{ name = 'Green';       hex = '#3DBE4B' },
    @{ name = 'Red';         hex = '#E63B2E' },
    @{ name = 'Black (dim)'; hex = '#000000' }
)
$MaxIntensity = 85       # tint cap, so the screen can never go fully dark
$RecommendedText = 'rec. 30-50'
$ThemeChoices = @(
    @{ key = 'system'; label = 'Match Windows' },
    @{ key = 'dark';   label = 'Always dark' },
    @{ key = 'light';  label = 'Always light' },
    @{ key = 'time';   label = 'By time of day' }
)

# Blue-light curve: at slider 100%, blue output is multiplied by
# BlueFloor and green by GreenFloor. 0.50 is the deepest value Windows
# accepts without the optional gamma-range registry unlock (see README).
$BlueFloor  = 0.50
$GreenFloor = 0.70

# --- Session state ---------------------------------------------------
$script:ScriptPath   = $PSCommandPath
$script:SettingsPath = Join-Path (Split-Path -Parent $PSCommandPath) 'settings.json'
$script:LogPath      = Join-Path (Split-Path -Parent $PSCommandPath) 'ScreenTint-log.txt'   # only if you turn the log on
$script:Overlays     = @()
$script:OrigRamps    = @{}
$script:WantRamps    = @{}           # the blue-cut curve each display should be showing
$script:HealAt       = New-Object 'System.Collections.Generic.List[DateTime]'   # pending gentle repairs
$script:RebuildAt    = [DateTime]::MinValue  # pending fresh rebuild (MinValue = none)
$script:LastPowerLine = ''           # 'Online' (charger) / 'Offline' (battery)
$script:PrevIconH    = [IntPtr]::Zero
$script:UiSync       = $false
$script:DialogOpen   = $false
$script:EditProfile  = 'day'
$script:LastActive   = ''
$script:LastLayout   = ''
$script:TickN        = 0
$script:PanelDark    = $null         # theme currently painted on the panel
$script:GuardFails   = 0             # consecutive checks that found the veil hidden
$script:LastGuard    = [DateTime]::UtcNow
$script:LastRebuild  = [DateTime]::MinValue
# ScreenTint yields the top spot to nobody (ReadingGuide yields to it),
# so the two apps settle into one steady order instead of leapfrogging.
$script:Friends      = [string[]]@()

# Default settings (used where settings.json is missing or invalid)
$script:S = @{
    enabled       = $true
    manualProfile = 'day'          # profile used when the schedule is off
    day           = @{ color = '#F7F3C2'; intensity = 40; blue = 25 }
    night         = @{ color = '#F5C21B'; intensity = 45; blue = 50 }
    schedule      = @{ enabled = $false; dayFrom = 8; dayTo = 18 }
    autostart     = $false
    diagnostics   = $false         # tray > Diagnostics log: writes ScreenTint-log.txt beside the script
    panelFontSize = 10.5
    panelTheme    = 'system'       # 'system' | 'dark' | 'light' | 'time' (time = day hours below)
    hotkeys       = @{ toggle = 'Ctrl+Shift+F9'; up = 'Ctrl+Shift+F12'; down = 'Ctrl+Shift+F11' }
}

# --- .NET / WinForms setup -------------------------------------------
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# Native helpers: window styles, topmost, DPI, hotkeys, gamma table.
# All plain user32/gdi32 calls - the same ones every desktop app uses.
if (-not ('ScreenTint.Native' -as [type])) {
# (Accessibility is the .NET Framework's screen-reader assembly; the
#  panel's sliders use it to report their value to Narrator and others.)
$stRefs = @('System.Windows.Forms', 'System', 'System.Drawing',
    [System.Reflection.Assembly]::Load('Accessibility, Version=4.0.0.0, Culture=neutral, PublicKeyToken=b03f5f7f11d50a3a').Location)
Add-Type -ReferencedAssemblies $stRefs -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
namespace ScreenTint {
  public static class Native {
    [DllImport("user32.dll")] public static extern int  GetWindowLong(IntPtr hWnd, int nIndex);
    [DllImport("user32.dll")] public static extern int  SetWindowLong(IntPtr hWnd, int nIndex, int dwNewLong);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);
    [DllImport("user32.dll")] public static extern bool SetWindowDisplayAffinity(IntPtr hWnd, uint dwAffinity);
    [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr value);
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern bool RegisterHotKey(IntPtr hWnd, int id, uint fsModifiers, uint vk);
    [DllImport("user32.dll")] public static extern bool UnregisterHotKey(IntPtr hWnd, int id);
    [DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr hIcon);
    [DllImport("user32.dll")] public static extern bool SetLayeredWindowAttributes(IntPtr hWnd, uint crKey, byte bAlpha, uint dwFlags);
    [DllImport("dwmapi.dll")] public static extern int  DwmSetWindowAttribute(IntPtr hWnd, int attr, ref int value, int size);
    [DllImport("gdi32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr CreateDC(string driver, string device, string port, IntPtr initData);
    [DllImport("gdi32.dll")] public static extern bool DeleteDC(IntPtr hDC);
    [DllImport("gdi32.dll")] public static extern bool GetDeviceGammaRamp(IntPtr hDC, ushort[] ramp);
    [DllImport("gdi32.dll")] public static extern bool SetDeviceGammaRamp(IntPtr hDC, ushort[] ramp);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    [DllImport("wtsapi32.dll")] public static extern bool WTSRegisterSessionNotification(IntPtr hWnd, int flags);
    [DllImport("wtsapi32.dll")] public static extern bool WTSUnRegisterSessionNotification(IntPtr hWnd);

    // True when the display's gamma curve still matches what we last set
    // (within a small tolerance, since drivers round the values). If the
    // curve can't be read, answers true - better to wait than to fight.
    public static bool GammaHolds(string device, ushort[] want, int tol) {
      if (want == null || want.Length != 768) return true;
      IntPtr dc = CreateDC(null, device, null, IntPtr.Zero);
      if (dc == IntPtr.Zero) return true;
      try {
        var cur = new ushort[768];
        if (!GetDeviceGammaRamp(dc, cur)) return true;
        for (int i = 0; i < 768; i++) if (Math.Abs(cur[i] - want[i]) > tol) return false;
        return true;
      } finally { DeleteDC(dc); }
    }
  }

  // Fresh list of monitors straight from Windows each time it's asked
  // (the WinForms Screen list can lag behind after display changes).
  public static class Displays {
    [StructLayout(LayoutKind.Sequential)] struct RECT { public int L, T, R, B; }
    [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)]
    struct MONITORINFOEX {
      public int cbSize; public RECT rcMonitor; public RECT rcWork; public uint dwFlags;
      [MarshalAs(UnmanagedType.ByValTStr, SizeConst=32)] public string szDevice;
    }
    delegate bool EnumProc(IntPtr hMon, IntPtr hdc, IntPtr rect, IntPtr data);
    [DllImport("user32.dll")] static extern bool EnumDisplayMonitors(IntPtr hdc, IntPtr clip, EnumProc cb, IntPtr data);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern bool GetMonitorInfo(IntPtr hMon, ref MONITORINFOEX mi);

    public class Monitor {
      public string Device;
      public System.Drawing.Rectangle Bounds;
    }
    public static Monitor[] All() {
      var list = new System.Collections.Generic.List<Monitor>();
      EnumProc cb = delegate(IntPtr h, IntPtr dc, IntPtr r, IntPtr d) {
        var mi = new MONITORINFOEX();
        mi.cbSize = Marshal.SizeOf(typeof(MONITORINFOEX));
        if (GetMonitorInfo(h, ref mi)) {
          var m = new Monitor();
          m.Device = mi.szDevice;
          m.Bounds = System.Drawing.Rectangle.FromLTRB(mi.rcMonitor.L, mi.rcMonitor.T, mi.rcMonitor.R, mi.rcMonitor.B);
          if (m.Bounds.Width > 0 && m.Bounds.Height > 0) list.Add(m);
        }
        return true;
      };
      try { EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, cb, IntPtr.Zero); } catch { }
      GC.KeepAlive(cb);
      return list.ToArray();
    }
  }
  // The guard: answers "can the user actually see this veil right now?"
  // Read-only questions about window order - it never reads pixels.
  public static class Guard {
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] static extern IntPtr GetTopWindow(IntPtr hWnd);
    [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr hWnd, uint uCmd);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr hWnd, out RECT r);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr hWnd, System.Text.StringBuilder s, int max);
    [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr hWnd, int nIndex);
    [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr hWnd, int attr, out int value, int size);

    // "Cloaked" = Windows keeps the window but stops drawing it (other
    // virtual desktop, some full-screen app transitions, etc.).
    public static bool IsCloaked(IntPtr h) {
      try { int v; return DwmGetWindowAttribute(h, 14, out v, 4) == 0 && v != 0; } catch { return false; }
    }
    [DllImport("user32.dll")] static extern bool GetLayeredWindowAttributes(IntPtr h, out uint key, out byte alpha, out uint flags);

    // The see-through level (0-255) Windows is using for the veil, or -1.
    public static int Alpha(IntPtr h) {
      uint k, f; byte a;
      try { return GetLayeredWindowAttributes(h, out k, out a, out f) ? a : -1; } catch { return -1; }
    }
    public static System.Drawing.Rectangle Rect(IntPtr h) {
      RECT r; if (!GetWindowRect(h, out r)) return System.Drawing.Rectangle.Empty;
      return System.Drawing.Rectangle.FromLTRB(r.Left, r.Top, r.Right, r.Bottom);
    }
    // One line about a veil window's state, for the diagnostics log.
    // (Only its own state - nothing about any other window.)
    public static string Describe(IntPtr h) {
      int ex = GetWindowLong(h, -20), cl = 0;
      try { DwmGetWindowAttribute(h, 14, out cl, 4); } catch { }
      var r = Rect(h);
      return string.Format("visible={0} cloaked={1} ontop={2} layered={3} clickthrough={4} alpha={5} rect={6},{7} {8}x{9}",
        IsWindowVisible(h) ? 1 : 0, cl, (ex & 0x8) != 0 ? 1 : 0, (ex & 0x80000) != 0 ? 1 : 0, (ex & 0x20) != 0 ? 1 : 0,
        Alpha(h), r.X, r.Y, r.Width, r.Height);
    }

    // 0 = fine
    // 1 = another app's window sits on top of it (or it lost always-on-top) -> raise it
    // 2 = hidden or cloaked -> re-show it
    public static int Check(IntPtr me, string[] friends) {
      if (!IsWindowVisible(me) || IsCloaked(me)) return 2;
      if ((GetWindowLong(me, -20) & 0x8) == 0) return 1;      // WS_EX_TOPMOST lost
      RECT m; if (!GetWindowRect(me, out m)) return 0;
      uint myPid; GetWindowThreadProcessId(me, out myPid);
      var sb = new System.Text.StringBuilder(64);
      // Walk down from the very top of the window pile until we reach ourselves.
      IntPtr w = GetTopWindow(IntPtr.Zero);
      for (int n = 0; w != IntPtr.Zero && w != me && n < 5000; n++, w = GetWindow(w, 2)) {
        if (!IsWindowVisible(w) || IsCloaked(w)) continue;
        RECT r; if (!GetWindowRect(w, out r)) continue;
        if (r.Right <= m.Left || r.Left >= m.Right || r.Bottom <= m.Top || r.Top >= m.Bottom) continue;
        uint pid; GetWindowThreadProcessId(w, out pid);
        if (pid == myPid) continue;                            // our own panel / dialogs
        if (friends != null && friends.Length > 0) {
          sb.Length = 0; GetWindowText(w, sb, 64);
          if (Array.IndexOf(friends, sb.ToString()) >= 0) continue;
        }
        return 1;
      }
      return 0;
    }
  }
  // Invisible message window that receives the registered hotkeys, and
  // hears Windows announce changes that can knock the tint out:
  //   charger plugged in or out, waking from sleep, unlocking,
  //   a display mode change (resolution, refresh rate, monitor added),
  //   and the desktop compositor restarting.
  // It only listens to these announcements - it never reads anything.
  public class HotkeyWindow : System.Windows.Forms.NativeWindow, IDisposable {
    public event Action<int> Pressed;
    public event Action<int, int> SystemChanged;   // (message number, its detail code)
    public HotkeyWindow() { CreateHandle(new System.Windows.Forms.CreateParams()); }
    protected override void WndProc(ref System.Windows.Forms.Message m) {
      if (m.Msg == 0x0312) { var h = Pressed; if (h != null) h((int)m.WParam); }
      bool sys = false;
      long wp = m.WParam.ToInt64();
      if (m.Msg == 0x007E) sys = true;                                   // WM_DISPLAYCHANGE
      if (m.Msg == 0x031E) sys = true;                                   // WM_DWMCOMPOSITIONCHANGED
      if (m.Msg == 0x0218 && (wp == 0x0A || wp == 0x07 || wp == 0x12)) sys = true;  // power: AC/battery, resume
      if (m.Msg == 0x02B1 && (wp == 0x1 || wp == 0x8)) sys = true;       // session: console connect, unlock
      base.WndProc(ref m);
      if (sys) { var s = SystemChanged; if (s != null) { try { s(m.Msg, (int)wp); } catch { } } }
    }
    public void Dispose() { DestroyHandle(); }
  }
  // One veil window. Its "never in the way" styles are part of how the
  // window is built, so WinForms can never quietly drop them later:
  //   0x20 transparent (clicks pass through) | 0x80 toolwindow (no Alt+Tab)
  //   0x08000000 never takes focus | 0x00080000 layered (see-through)
  // ShowWithoutActivation: appearing never pulls focus from your work.
  public class VeilForm : System.Windows.Forms.Form {
    protected override bool ShowWithoutActivation { get { return true; } }
    protected override System.Windows.Forms.CreateParams CreateParams {
      get { var cp = base.CreateParams; cp.ExStyle |= 0x20 | 0x80 | 0x08000000 | 0x00080000; return cp; }
    }
  }

  // Settings window with WS_EX_COMPOSITED: Windows paints the whole panel
  // off-screen in one pass, so the moving background never flickers.
  public class CompositedForm : System.Windows.Forms.Form {
    protected override System.Windows.Forms.CreateParams CreateParams {
      get { var cp = base.CreateParams; cp.ExStyle |= 0x02000000; return cp; }
    }
  }

  // The panel's backdrop: a large, very dim wireframe cuboctahedron
  // (triangle face up) turning slowly around the vertical axis.
  // Purely decorative - it draws a few lines and nothing else.
  public class CuboctaPanel : System.Windows.Forms.FlowLayoutPanel {
    static readonly double[][] V;
    static readonly int[][] E;
    static CuboctaPanel() {
      var raw = new System.Collections.Generic.List<double[]>();
      int[][] pat = { new[]{1,1,0}, new[]{1,0,1}, new[]{0,1,1} };
      foreach (var p in pat) foreach (int a in new[]{1,-1}) foreach (int b in new[]{1,-1}) {
        var q = new double[3]; int[] sg = { a, b }; int i = 0;
        for (int k = 0; k < 3; k++) q[k] = p[k] == 0 ? 0 : sg[i++];
        raw.Add(q);
      }
      // Tip the solid so a triangle face points straight up: rotate the
      // (1,1,1) direction onto the vertical axis (Rodrigues' formula).
      double[] ax = { -1 / Math.Sqrt(2), 0, 1 / Math.Sqrt(2) };
      double th = Math.Acos(1 / Math.Sqrt(3)), c = Math.Cos(th), s = Math.Sin(th);
      V = new double[12][];
      for (int n = 0; n < 12; n++) {
        var v = raw[n];
        double kv = ax[0]*v[0] + ax[1]*v[1] + ax[2]*v[2];
        double[] cr = { ax[1]*v[2] - ax[2]*v[1], ax[2]*v[0] - ax[0]*v[2], ax[0]*v[1] - ax[1]*v[0] };
        V[n] = new double[3];
        for (int k = 0; k < 3; k++) V[n][k] = v[k]*c + cr[k]*s + ax[k]*kv*(1 - c);
      }
      // Edges: vertex pairs at distance sqrt(2) - 24 of them.
      var el = new System.Collections.Generic.List<int[]>();
      for (int i = 0; i < 12; i++) for (int j = i + 1; j < 12; j++) {
        double d = 0; for (int k = 0; k < 3; k++) d += (raw[i][k]-raw[j][k]) * (raw[i][k]-raw[j][k]);
        if (Math.Abs(d - 2) < 1e-6) el.Add(new[]{ i, j });
      }
      E = el.ToArray();
    }

    [DllImport("user32.dll")] static extern bool SystemParametersInfo(uint action, uint param, ref bool value, uint ini);

    readonly System.Windows.Forms.Timer tick = new System.Windows.Forms.Timer();
    readonly System.Diagnostics.Stopwatch clock = System.Diagnostics.Stopwatch.StartNew();
    bool show = true;
    public bool ShowFigure {             // off in high contrast
      get { return show; }
      set { show = value; UpdateTimer(); Invalidate(true); }
    }
    public double Period     = 60;     // seconds per full turn
    public int    Depth      = 12;     // how far (0-255) the nearest lines step away from the background

    public CuboctaPanel() {
      SetStyle(System.Windows.Forms.ControlStyles.OptimizedDoubleBuffer
             | System.Windows.Forms.ControlStyles.AllPaintingInWmPaint
             | System.Windows.Forms.ControlStyles.ResizeRedraw, true);
      tick.Interval = 33;   // about 30 frames a second
      tick.Tick += delegate { if (Visible && show) RepaintFigure(); };
    }

    // Each frame repaints only the see-through parts of the panel.
    // Solid native controls (the theme dropdown, the number boxes, the
    // buttons) are left out of the repaint: they hide the figure anyway,
    // and redrawing a dropdown 30 times a second makes it blink.
    void RepaintFigure() {
      using (var rg = new System.Drawing.Region(ClientRectangle)) {
        ExcludeSolid(this, rg);
        Invalidate(rg, true);
      }
    }
    void ExcludeSolid(System.Windows.Forms.Control parent, System.Drawing.Region rg) {
      foreach (System.Windows.Forms.Control c in parent.Controls) {
        if (!c.Visible) continue;
        if (c is System.Windows.Forms.ComboBox || c is System.Windows.Forms.UpDownBase ||
            (c is System.Windows.Forms.Button) ||
            c is System.Windows.Forms.TextBoxBase) {
          rg.Exclude(RectangleToClient(parent.RectangleToScreen(c.Bounds)));
        } else if (c.HasChildren) {
          ExcludeSolid(c, rg);
        }
      }
    }

    // Windows' "Show animations" switch (Settings > Accessibility > Visual
    // effects). When it's off the figure stays still.
    static bool AnimationsOn() {
      bool on = true;
      try { if (!SystemParametersInfo(0x1042, 0, ref on, 0)) on = true; } catch { on = true; }
      return on;
    }

    void UpdateTimer() {
      if (Visible && show && AnimationsOn()) tick.Start(); else tick.Stop();
    }
    protected override void OnVisibleChanged(EventArgs e) { base.OnVisibleChanged(e); UpdateTimer(); }

    protected override void Dispose(bool disposing) {
      if (disposing) { tick.Stop(); tick.Dispose(); }
      base.Dispose(disposing);
    }

    protected override void OnPaintBackground(System.Windows.Forms.PaintEventArgs e) {
      base.OnPaintBackground(e);
      if (!show || Period <= 0) return;
      var g = e.Graphics;
      float w = ClientSize.Width, h = ClientSize.Height;
      if (w < 2 || h < 2) return;
      double sc = Math.Max(w, h) / 2.0 / Math.Sqrt(2);   // fills the width; top and bottom crop
      double cx = w / 2.0, cy = h / 2.0;
      double t = tick.Enabled ? clock.Elapsed.TotalSeconds : 0;
      double yaw = t * 2 * Math.PI / Period + 0.35, tilt = 0.28;
      double cyw = Math.Cos(yaw), syw = Math.Sin(yaw), ct = Math.Cos(tilt), st = Math.Sin(tilt);
      var px = new double[12]; var py = new double[12]; var pz = new double[12];
      for (int n = 0; n < 12; n++) {
        var v = V[n];
        double x1 = v[0]*cyw + v[2]*syw, z1 = -v[0]*syw + v[2]*cyw;
        px[n] = cx + x1 * sc;
        py[n] = cy - (v[1]*ct - z1*st) * sc;
        pz[n] = v[1]*st + z1*ct;
      }
      var bg = BackColor;
      int dir = bg.GetBrightness() < 0.5f ? 1 : -1;        // lighter on dark, darker on light
      float pw = Math.Max(1f, g.DpiX / 96f);
      var old = g.SmoothingMode;
      g.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
      foreach (var ed in E) {
        double z = (pz[ed[0]] + pz[ed[1]]) / 2 / Math.Sqrt(2);   // -1 far .. +1 near
        double m = 0.55 + 0.45 * (z + 1) / 2;                     // far edges fade further
        int d = (int)Math.Round(dir * Depth * m);
        var col = System.Drawing.Color.FromArgb(Clamp(bg.R + d), Clamp(bg.G + d), Clamp(bg.B + d));
        using (var pen = new System.Drawing.Pen(col, pw))
          g.DrawLine(pen, (float)px[ed[0]], (float)py[ed[0]], (float)px[ed[1]], (float)py[ed[1]]);
      }
      g.SmoothingMode = old;
    }
    static int Clamp(int v) { return v < 0 ? 0 : (v > 255 ? 255 : v); }
  }

  // The "Panel theme" picker, drawn by this app itself. It looks like the
  // standard dropdown it replaces, but the standard one is a Windows
  // control that paints on its own schedule and blinked under the
  // panel's smooth (double-buffered) drawing. This one is painted in the
  // same pass as everything else, so it can't blink.
  // Click, Space, Enter, Alt+Down or F4 opens the list; Up/Down change
  // the choice directly; Esc closes the list.
  public class ThemePicker : System.Windows.Forms.Control {
    public readonly System.Collections.Generic.List<string> Items = new System.Collections.Generic.List<string>();
    int sel = -1;
    bool dropped;
    DateTime closedAt = DateTime.MinValue;
    public System.Drawing.Color BoxBack    = System.Drawing.SystemColors.Window;
    public System.Drawing.Color BoxBorder  = System.Drawing.SystemColors.ControlDark;
    public System.Drawing.Color ButtonBack = System.Drawing.SystemColors.Control;
    public System.Drawing.Color ArrowColor = System.Drawing.SystemColors.ControlText;
    public event EventHandler SelectedIndexChanged;

    public ThemePicker() {
      SetStyle(System.Windows.Forms.ControlStyles.UserPaint
             | System.Windows.Forms.ControlStyles.AllPaintingInWmPaint
             | System.Windows.Forms.ControlStyles.OptimizedDoubleBuffer
             | System.Windows.Forms.ControlStyles.ResizeRedraw
             | System.Windows.Forms.ControlStyles.Selectable, true);
      TabStop = true;
      AccessibleRole = System.Windows.Forms.AccessibleRole.ComboBox;
    }

    public string Current { get { return (sel >= 0 && sel < Items.Count) ? Items[sel] : ""; } }
    public int SelectedIndex {
      get { return sel; }
      set {
        int v = Math.Max(-1, Math.Min(Items.Count - 1, value));
        if (v == sel) return;
        sel = v; Invalidate();
        AccessibilityNotifyClients(System.Windows.Forms.AccessibleEvents.ValueChange, -1);
        var h = SelectedIndexChanged; if (h != null) h(this, EventArgs.Empty);
      }
    }

    protected override System.Drawing.Size DefaultSize { get { return new System.Drawing.Size(140, 26); } }
    protected override void OnFontChanged(EventArgs e) { base.OnFontChanged(e); Height = Font.Height + 8; }
    protected override void OnCreateControl() { base.OnCreateControl(); Height = Font.Height + 8; }
    int ArrowW { get { return Math.Max(16, Font.Height); } }

    protected override void OnPaint(System.Windows.Forms.PaintEventArgs e) {
      var g = e.Graphics;
      int w = Width, h = Height, aw = ArrowW;
      using (var b = new System.Drawing.SolidBrush(BoxBack)) g.FillRectangle(b, 0, 0, w, h);
      using (var b = new System.Drawing.SolidBrush(ButtonBack)) g.FillRectangle(b, w - aw, 0, aw, h);
      var tr = new System.Drawing.Rectangle(3, 3, w - aw - 5, h - 6);
      bool hi = Focused && !dropped;
      if (hi) g.FillRectangle(System.Drawing.SystemBrushes.Highlight, tr);
      System.Windows.Forms.TextRenderer.DrawText(g, Current, Font,
        new System.Drawing.Rectangle(tr.X + 2, tr.Y, tr.Width - 2, tr.Height),
        hi ? System.Drawing.SystemColors.HighlightText : ForeColor,
        System.Windows.Forms.TextFormatFlags.VerticalCenter | System.Windows.Forms.TextFormatFlags.Left |
        System.Windows.Forms.TextFormatFlags.EndEllipsis | System.Windows.Forms.TextFormatFlags.NoPrefix);
      int cx = w - aw / 2 - 1, cy = h / 2, s = Math.Max(3, Font.Height / 6);
      var tri = new[] { new System.Drawing.Point(cx - s, cy - s / 2), new System.Drawing.Point(cx + s + 1, cy - s / 2),
                        new System.Drawing.Point(cx, cy + s / 2 + 1) };
      using (var b = new System.Drawing.SolidBrush(ArrowColor)) g.FillPolygon(b, tri);
      using (var p = new System.Drawing.Pen(BoxBorder)) g.DrawRectangle(p, 0, 0, w - 1, h - 1);
    }

    protected override bool IsInputKey(System.Windows.Forms.Keys k) {
      switch (k & System.Windows.Forms.Keys.KeyCode) {
        case System.Windows.Forms.Keys.Up: case System.Windows.Forms.Keys.Down:
        case System.Windows.Forms.Keys.Left: case System.Windows.Forms.Keys.Right: return true;
      }
      return base.IsInputKey(k);
    }
    protected override void OnKeyDown(System.Windows.Forms.KeyEventArgs e) {
      var k = e.KeyCode;
      if ((k == System.Windows.Forms.Keys.Down && e.Alt) || k == System.Windows.Forms.Keys.F4 ||
          k == System.Windows.Forms.Keys.Space || k == System.Windows.Forms.Keys.Enter) { OpenList(); e.Handled = true; return; }
      if (k == System.Windows.Forms.Keys.Down || k == System.Windows.Forms.Keys.Right) { SelectedIndex = Math.Min(Items.Count - 1, sel + 1); e.Handled = true; return; }
      if (k == System.Windows.Forms.Keys.Up || k == System.Windows.Forms.Keys.Left) { SelectedIndex = Math.Max(0, sel - 1); e.Handled = true; return; }
      base.OnKeyDown(e);
    }
    protected override void OnMouseDown(System.Windows.Forms.MouseEventArgs e) {
      base.OnMouseDown(e);
      if (e.Button != System.Windows.Forms.MouseButtons.Left) return;
      Focus();
      // A click on the picker while its list is open closes the list
      // (Windows does that first); don't re-open it straight away.
      if ((DateTime.UtcNow - closedAt).TotalMilliseconds < 250) return;
      OpenList();
    }
    protected override void OnGotFocus(EventArgs e)  { base.OnGotFocus(e);  Invalidate(); }
    protected override void OnLostFocus(EventArgs e) { base.OnLostFocus(e); Invalidate(); }

    void OpenList() {
      if (dropped || Items.Count == 0) return;
      var lb = new System.Windows.Forms.ListBox();
      lb.Font = Font;
      lb.BorderStyle = System.Windows.Forms.BorderStyle.FixedSingle;
      lb.BackColor = BoxBack; lb.ForeColor = ForeColor;
      lb.IntegralHeight = false;
      foreach (var s in Items) lb.Items.Add(s);
      lb.SelectedIndex = sel;
      lb.Size = new System.Drawing.Size(Width, lb.ItemHeight * Items.Count + 4);
      var host = new System.Windows.Forms.ToolStripControlHost(lb);
      host.Margin = System.Windows.Forms.Padding.Empty; host.Padding = System.Windows.Forms.Padding.Empty;
      host.AutoSize = false; host.Size = lb.Size;
      var dd = new System.Windows.Forms.ToolStripDropDown();
      dd.Padding = System.Windows.Forms.Padding.Empty; dd.Margin = System.Windows.Forms.Padding.Empty;
      dd.DropShadowEnabled = false; dd.AutoSize = false; dd.Size = lb.Size;
      dd.Items.Add(host);
      lb.MouseMove += delegate(object o, System.Windows.Forms.MouseEventArgs me) {
        int i = lb.IndexFromPoint(me.Location);
        if (i >= 0 && i != lb.SelectedIndex) lb.SelectedIndex = i;   // highlight follows the mouse
      };
      lb.MouseClick += delegate(object o, System.Windows.Forms.MouseEventArgs me) {
        int i = lb.IndexFromPoint(me.Location);
        dd.Close();
        if (i >= 0) SelectedIndex = i;
      };
      lb.KeyDown += delegate(object o, System.Windows.Forms.KeyEventArgs ke) {
        if (ke.KeyCode == System.Windows.Forms.Keys.Enter) {
          int i = lb.SelectedIndex; dd.Close(); if (i >= 0) SelectedIndex = i; ke.Handled = true;
        } else if (ke.KeyCode == System.Windows.Forms.Keys.Escape) { dd.Close(); ke.Handled = true; }
      };
      dd.Closed += delegate(object o, System.Windows.Forms.ToolStripDropDownClosedEventArgs ce) {
        dropped = false; closedAt = DateTime.UtcNow; Invalidate();
        BeginInvoke((System.Windows.Forms.MethodInvoker)delegate { dd.Dispose(); });
      };
      dropped = true; Invalidate();
      dd.Show(this, new System.Drawing.Point(0, Height));
      lb.Focus();
    }

    protected override System.Windows.Forms.AccessibleObject CreateAccessibilityInstance() { return new Acc(this); }
    class Acc : System.Windows.Forms.Control.ControlAccessibleObject {
      readonly ThemePicker p;
      public Acc(ThemePicker o) : base(o) { p = o; }
      public override string Value { get { return p.Current; } set { } }
      public override System.Windows.Forms.AccessibleRole Role { get { return System.Windows.Forms.AccessibleRole.ComboBox; } }
    }
  }

  // A plain slider that, unlike the standard one, can let the background
  // show through. Same properties as TrackBar for what this script uses.
  // Keys: Left/Down and Right/Up step, Page Up/Down jump, Home/End = ends.
  public class ThinSlider : System.Windows.Forms.Control {
    int min = 0, max = 100, val = 0;
    bool dragging;
    public int SmallChange = 1, LargeChange = 5, TickFrequency = 5;
    public System.Drawing.Color TrackColor = System.Drawing.SystemColors.ControlDark;
    public System.Drawing.Color ThumbColor = System.Drawing.SystemColors.ControlText;
    public System.Drawing.Color TickColor  = System.Drawing.SystemColors.GrayText;
    public event EventHandler ValueChanged;

    public ThinSlider() {
      SetStyle(System.Windows.Forms.ControlStyles.SupportsTransparentBackColor
             | System.Windows.Forms.ControlStyles.UserPaint
             | System.Windows.Forms.ControlStyles.AllPaintingInWmPaint
             | System.Windows.Forms.ControlStyles.OptimizedDoubleBuffer
             | System.Windows.Forms.ControlStyles.ResizeRedraw
             | System.Windows.Forms.ControlStyles.Selectable, true);
      BackColor = System.Drawing.Color.Transparent;
      TabStop = true;
      AccessibleRole = System.Windows.Forms.AccessibleRole.Slider;
    }

    public int Minimum { get { return min; } set { min = value; if (max < min) max = min; Value = val; Invalidate(); } }
    public int Maximum { get { return max; } set { max = value; if (min > max) min = max; Value = val; Invalidate(); } }
    public int Value {
      get { return val; }
      set {
        int v = Math.Max(min, Math.Min(max, value));
        if (v == val) return;
        val = v; Invalidate();
        AccessibilityNotifyClients(System.Windows.Forms.AccessibleEvents.ValueChange, -1);
        var h = ValueChanged; if (h != null) h(this, EventArgs.Empty);
      }
    }

    protected override System.Drawing.Size DefaultSize { get { return new System.Drawing.Size(200, 40); } }
    protected override void OnFontChanged(EventArgs e) { base.OnFontChanged(e); Height = (int)(Font.Height * 2.1); }
    protected override void OnCreateControl() { base.OnCreateControl(); Height = (int)(Font.Height * 2.1); }

    int Pad   { get { return Math.Max(6, Font.Height / 2); } }
    int ThumbW { get { return Math.Max(7, Font.Height * 2 / 5); } }
    int ThumbH { get { return Math.Max(14, Font.Height); } }
    int TrackY { get { return Math.Max(ThumbH / 2 + 2, Height / 3); } }
    float XFor(int v) {
      int span = Math.Max(1, max - min);
      return Pad + (float)(v - min) / span * (Width - 2 * Pad);
    }
    int ValueAt(int x) {
      double f = (x - Pad) / (double)Math.Max(1, Width - 2 * Pad);
      return min + (int)Math.Round(Math.Max(0, Math.Min(1, f)) * (max - min));
    }

    protected override void OnPaint(System.Windows.Forms.PaintEventArgs e) {
      var g = e.Graphics;
      int ty = TrackY, x0 = Pad, x1 = Width - Pad;
      int th = Math.Max(3, Font.Height / 6);
      using (var p = new System.Drawing.Pen(TrackColor)) g.DrawRectangle(p, x0, ty - th / 2, x1 - x0, th);
      if (TickFrequency > 0) using (var b = new System.Drawing.SolidBrush(TickColor)) {
        int dot = Math.Max(1, Font.Height / 12), tyk = ty + ThumbH / 2 + 3;
        for (int v = min; v <= max; v += TickFrequency) g.FillRectangle(b, XFor(v) - dot / 2f, tyk, dot, dot);
        if ((max - min) % TickFrequency != 0) g.FillRectangle(b, XFor(max) - dot / 2f, tyk, dot, dot);
      }
      float cx = XFor(val);
      var r = new System.Drawing.RectangleF(cx - ThumbW / 2f, ty - ThumbH / 2f, ThumbW, ThumbH);
      using (var b = new System.Drawing.SolidBrush(ThumbColor)) g.FillRectangle(b, r);
      if (Focused && ShowFocusCues) {
        var fr = System.Drawing.Rectangle.Round(r); fr.Inflate(3, 3);
        using (var p = new System.Drawing.Pen(ThumbColor) { DashStyle = System.Drawing.Drawing2D.DashStyle.Dot }) g.DrawRectangle(p, fr);
      }
    }

    protected override bool IsInputKey(System.Windows.Forms.Keys k) {
      switch (k & System.Windows.Forms.Keys.KeyCode) {
        case System.Windows.Forms.Keys.Left: case System.Windows.Forms.Keys.Right:
        case System.Windows.Forms.Keys.Up:   case System.Windows.Forms.Keys.Down:
        case System.Windows.Forms.Keys.PageUp: case System.Windows.Forms.Keys.PageDown:
        case System.Windows.Forms.Keys.Home: case System.Windows.Forms.Keys.End: return true;
      }
      return base.IsInputKey(k);
    }
    protected override void OnKeyDown(System.Windows.Forms.KeyEventArgs e) {
      switch (e.KeyCode) {
        case System.Windows.Forms.Keys.Left:  case System.Windows.Forms.Keys.Down:     Value = val - SmallChange; break;
        case System.Windows.Forms.Keys.Right: case System.Windows.Forms.Keys.Up:       Value = val + SmallChange; break;
        case System.Windows.Forms.Keys.PageDown: Value = val - LargeChange; break;
        case System.Windows.Forms.Keys.PageUp:   Value = val + LargeChange; break;
        case System.Windows.Forms.Keys.Home: Value = min; break;
        case System.Windows.Forms.Keys.End:  Value = max; break;
        default: base.OnKeyDown(e); return;
      }
      e.Handled = true;
    }
    protected override void OnMouseDown(System.Windows.Forms.MouseEventArgs e) {
      base.OnMouseDown(e);
      if (e.Button != System.Windows.Forms.MouseButtons.Left) return;
      Focus(); dragging = true; Capture = true; Value = ValueAt(e.X);
    }
    protected override void OnMouseMove(System.Windows.Forms.MouseEventArgs e) {
      base.OnMouseMove(e);
      if (dragging) Value = ValueAt(e.X);
    }
    protected override void OnMouseUp(System.Windows.Forms.MouseEventArgs e) {
      base.OnMouseUp(e); dragging = false; Capture = false;
    }
    protected override void OnMouseWheel(System.Windows.Forms.MouseEventArgs e) {
      base.OnMouseWheel(e);
      Value = val + (e.Delta > 0 ? SmallChange : -SmallChange);
    }
    protected override void OnGotFocus(EventArgs e)  { base.OnGotFocus(e);  Invalidate(); }
    protected override void OnLostFocus(EventArgs e) { base.OnLostFocus(e); Invalidate(); }

    protected override System.Windows.Forms.AccessibleObject CreateAccessibilityInstance() { return new Acc(this); }
    class Acc : System.Windows.Forms.Control.ControlAccessibleObject {
      readonly ThinSlider s;
      public Acc(ThinSlider o) : base(o) { s = o; }
      public override string Value { get { return s.Value.ToString() + "%"; } set { } }
      public override System.Windows.Forms.AccessibleRole Role { get { return System.Windows.Forms.AccessibleRole.Slider; } }
    }
  }
}
"@
}

# Crisp coordinates on high-DPI / mixed-DPI monitor setups.
try { $null = [ScreenTint.Native]::SetProcessDpiAwarenessContext([IntPtr](-4)) }
catch { try { $null = [ScreenTint.Native]::SetProcessDPIAware() } catch {} }

[System.Windows.Forms.Application]::EnableVisualStyles()

# --- Small helpers ---------------------------------------------------
function ColorFromHex([string]$hex) { [System.Drawing.ColorTranslator]::FromHtml($hex) }
function HexFromColor($c) { '#{0:X2}{1:X2}{2:X2}' -f $c.R, $c.G, $c.B }
function Clamp-Intensity([int]$v) { [Math]::Max(0, [Math]::Min($MaxIntensity, $v)) }
function Clamp-Blue([int]$v) { [Math]::Max(0, [Math]::Min(100, $v)) }

function Load-Settings {
    if (-not (Test-Path $script:SettingsPath)) { return }
    try {
        $j = Get-Content -Path $script:SettingsPath -Raw | ConvertFrom-Json
        # Copy fields one by one, validating as we go - a corrupt or
        # hand-edited file can never crash the app or inject anything.
        if ($j.enabled -is [bool]) { $script:S.enabled = $j.enabled }
        if ($j.manualProfile -in @('day','night')) { $script:S.manualProfile = $j.manualProfile }
        foreach ($n in @('day','night')) {
            $p = $j.$n
            if ($p) {
                if ("$($p.color)" -match '^#[0-9A-Fa-f]{6}$') { $script:S[$n].color = "$($p.color)" }
                if ($null -ne $p.intensity) { try { $script:S[$n].intensity = Clamp-Intensity ([int]$p.intensity) } catch {} }
                if ($null -ne $p.blue)      { try { $script:S[$n].blue      = Clamp-Blue ([int]$p.blue) } catch {} }
            }
        }
        if ($j.schedule) {
            if ($j.schedule.enabled -is [bool]) { $script:S.schedule.enabled = $j.schedule.enabled }
            if ($null -ne $j.schedule.dayFrom) { try { $v = [int]$j.schedule.dayFrom; if ($v -ge 0 -and $v -le 23) { $script:S.schedule.dayFrom = $v } } catch {} }
            if ($null -ne $j.schedule.dayTo)   { try { $v = [int]$j.schedule.dayTo;   if ($v -ge 0 -and $v -le 24) { $script:S.schedule.dayTo   = $v } } catch {} }
        }
        if ($j.autostart -is [bool]) { $script:S.autostart = $j.autostart }
        if ($j.diagnostics -is [bool]) { $script:S.diagnostics = $j.diagnostics }
        try { $f = [double]$j.panelFontSize; if ($f -ge 7 -and $f -le 24) { $script:S.panelFontSize = $f } } catch {}
        if ($j.panelTheme -in @('system','dark','light','time')) { $script:S.panelTheme = "$($j.panelTheme)" }
        if ($j.hotkeys) {
            foreach ($hk in @('toggle','up','down')) {
                $v = $j.hotkeys.$hk
                if ($v -is [string] -and $v.Length -le 40) { $script:S.hotkeys[$hk] = $v }
            }
        }
    } catch { }  # unreadable file -> keep defaults
}

function Save-Settings {
    try {
        $script:S | ConvertTo-Json -Depth 5 | Set-Content -Path $script:SettingsPath -Encoding UTF8
    } catch { }  # a failed save must never break the filter itself
}

function In-HourSpan([int]$h, [int]$from, [int]$to) {
    # True when hour $h is inside [from, to). Handles spans that cross
    # midnight, e.g. 20 -> 6.
    if ($from -le $to) { ($h -ge $from) -and ($h -lt $to) }
    else               { ($h -ge $from) -or  ($h -lt $to) }
}

function Is-DayHours {
    In-HourSpan (Get-Date).Hour ([int]$script:S.schedule.dayFrom) ([int]$script:S.schedule.dayTo)
}

function Get-ActiveProfileName {
    if ($script:S.schedule.enabled) {
        if (Is-DayHours) { 'day' } else { 'night' }
    } else { $script:S.manualProfile }
}

# --- Hotkeys ---------------------------------------------------------
$script:NamedKeys = @{
    HOME = 0x24; END = 0x23; PGUP = 0x21; PAGEUP = 0x21; PGDN = 0x22; PAGEDOWN = 0x22
    INS = 0x2D; INSERT = 0x2D; DEL = 0x2E; DELETE = 0x2E; UP = 0x26; DOWN = 0x28
    LEFT = 0x25; RIGHT = 0x27; SPACE = 0x20; TAB = 0x09; PAUSE = 0x13; BACKSPACE = 0x08
}

function Parse-Hotkey([string]$spec) {
    # "Ctrl+Shift+F9" -> @{ mods = ..; vk = .. }, or $null if unusable
    if (-not $spec -or $spec.Trim() -match '^(?i)(none|off|0)$') { return $null }
    $mods = 0; $vk = -1
    foreach ($raw in ($spec -split '\+')) {
        $t = $raw.Trim().ToUpperInvariant()
        if     ($t -in @('CTRL','CONTROL'))  { $mods = $mods -bor 0x2 }
        elseif ($t -eq 'ALT')                { $mods = $mods -bor 0x1 }
        elseif ($t -eq 'SHIFT')              { $mods = $mods -bor 0x4 }
        elseif ($t -in @('WIN','WINDOWS'))   { $mods = $mods -bor 0x8 }
        elseif ($t -match '^F([1-9]|1[0-9]|2[0-4])$') { $vk = 0x6F + [int]$Matches[1] }
        elseif ($t -match '^[A-Z0-9]$')      { $vk = [int][char]$t }
        elseif ($script:NamedKeys.ContainsKey($t)) { $vk = $script:NamedKeys[$t] }
        else { return $null }   # unknown token -> treat whole spec as invalid
    }
    if ($vk -lt 0) { return $null }
    @{ mods = $mods; vk = $vk }
}

function Register-Hotkeys {
    if (-not $script:HK) { return }
    foreach ($id in 1..3) { $null = [ScreenTint.Native]::UnregisterHotKey($script:HK.Handle, $id) }
    $t = Parse-Hotkey $script:S.hotkeys.toggle
    $u = Parse-Hotkey $script:S.hotkeys.up
    $d = Parse-Hotkey $script:S.hotkeys.down
    # 0x4000 = no key-repeat (toggle only; up/down repeat while held)
    if ($t) { $null = [ScreenTint.Native]::RegisterHotKey($script:HK.Handle, 1, ($t.mods -bor 0x4000), $t.vk) }
    if ($u) { $null = [ScreenTint.Native]::RegisterHotKey($script:HK.Handle, 2, $u.mods, $u.vk) }
    if ($d) { $null = [ScreenTint.Native]::RegisterHotKey($script:HK.Handle, 3, $d.mods, $d.vk) }
}

# --- Gamma (true blue-light reduction) -------------------------------
function Get-DisplayNames {
    [ScreenTint.Displays]::All() | ForEach-Object { $_.Device }
}

function New-ScaledRamp($orig, [double]$rM, [double]$gM, [double]$bM) {
    # Scales the display's own gamma curve (or the identity curve when
    # none was captured), preserving any color calibration underneath.
    $ramp = New-Object 'System.UInt16[]' 768
    for ($i = 0; $i -lt 256; $i++) {
        $idn = $i * 257
        $r = if ($orig) { [double]$orig[$i] }       else { [double]$idn }
        $g = if ($orig) { [double]$orig[256 + $i] } else { [double]$idn }
        $b = if ($orig) { [double]$orig[512 + $i] } else { [double]$idn }
        $ramp[$i]       = [uint16][Math]::Max(0, [Math]::Min(65535, $r * $rM))
        $ramp[256 + $i] = [uint16][Math]::Max(0, [Math]::Min(65535, $g * $gM))
        $ramp[512 + $i] = [uint16][Math]::Max(0, [Math]::Min(65535, $b * $bM))
    }
    ,$ramp
}

function Save-OriginalRamps {
    # Remember each display's current curve once, so exit can restore it.
    foreach ($d in Get-DisplayNames) {
        if ($script:OrigRamps.ContainsKey($d)) { continue }
        $dc = [ScreenTint.Native]::CreateDC($null, $d, $null, [IntPtr]::Zero)
        if ($dc -eq [IntPtr]::Zero) { continue }
        try {
            $r = New-Object 'System.UInt16[]' 768
            if ([ScreenTint.Native]::GetDeviceGammaRamp($dc, $r)) { $script:OrigRamps[$d] = $r }
        } finally { $null = [ScreenTint.Native]::DeleteDC($dc) }
    }
}

function Apply-Gamma([int]$blue) {
    $blue = Clamp-Blue $blue
    if ($blue -le 0) { Restore-Ramps; return }
    $bM = 1.0 - (1.0 - $BlueFloor)  * ($blue / 100.0)
    $gM = 1.0 - (1.0 - $GreenFloor) * ($blue / 100.0)
    foreach ($d in Get-DisplayNames) {
        $dc = [ScreenTint.Native]::CreateDC($null, $d, $null, [IntPtr]::Zero)
        if ($dc -eq [IntPtr]::Zero) { continue }
        try {
            $orig = $null
            if ($script:OrigRamps.ContainsKey($d)) { $orig = $script:OrigRamps[$d] }
            $ramp = New-ScaledRamp $orig 1.0 $gM $bM
            $ok = [ScreenTint.Native]::SetDeviceGammaRamp($dc, $ramp)
            if (-not $ok -and $orig) {
                # A calibrated curve scaled down may leave Windows' accepted
                # range; fall back to scaling the plain identity curve.
                $ramp = New-ScaledRamp $null 1.0 $gM $bM
                $ok = [ScreenTint.Native]::SetDeviceGammaRamp($dc, $ramp)
            }
            # Remember what this display should show, so Check-Gamma can
            # notice if something (a driver, a power change) resets it.
            if ($ok) { $script:WantRamps[$d] = $ramp }
            else { $script:WantRamps.Remove($d); Write-Log "blue cut: Windows refused the color curve on $d" }
        } finally { $null = [ScreenTint.Native]::DeleteDC($dc) }
    }
}

function Check-Gamma {
    # Cheap look (every 2 s): is the blue cut still in place on every
    # display? Plugging in a charger or a display mode change can make
    # the graphics driver quietly reset it. Re-applies only if needed.
    foreach ($d in @($script:WantRamps.Keys)) {
        if (-not [ScreenTint.Native]::GammaHolds($d, $script:WantRamps[$d], 1024)) {
            Write-Log "blue cut: something reset the color curve on $d - re-applying"
            $p = $script:S[(Get-ActiveProfileName)]
            Apply-Gamma ([int]$p.blue)
            return
        }
    }
}

function Restore-Ramps {
    $script:WantRamps = @{}   # nothing to keep enforcing
    foreach ($d in Get-DisplayNames) {
        $dc = [ScreenTint.Native]::CreateDC($null, $d, $null, [IntPtr]::Zero)
        if ($dc -eq [IntPtr]::Zero) { continue }
        try {
            $r = if ($script:OrigRamps.ContainsKey($d)) { $script:OrigRamps[$d] } else { New-ScaledRamp $null 1.0 1.0 1.0 }
            $null = [ScreenTint.Native]::SetDeviceGammaRamp($dc, $r)
        } finally { $null = [ScreenTint.Native]::DeleteDC($dc) }
    }
}

function Reset-Gamma {
    # Escape hatch: push a clean identity curve to every display and
    # re-capture it as the baseline (useful if colors ever look stuck).
    foreach ($d in Get-DisplayNames) {
        $dc = [ScreenTint.Native]::CreateDC($null, $d, $null, [IntPtr]::Zero)
        if ($dc -eq [IntPtr]::Zero) { continue }
        try { $null = [ScreenTint.Native]::SetDeviceGammaRamp($dc, (New-ScaledRamp $null 1.0 1.0 1.0)) }
        finally { $null = [ScreenTint.Native]::DeleteDC($dc) }
    }
    $script:OrigRamps = @{}
    Save-OriginalRamps
    Apply-Tint
}

# --- The overlay windows (the tint veil) -----------------------------
function Get-VeilLook {
    # The color and see-through level the veil should have right now.
    $p = $script:S[(Get-ActiveProfileName)]
    @{ color = (ColorFromHex $p.color); opacity = (Clamp-Intensity ([int]$p.intensity)) / 100.0 }
}

function New-Overlay($bounds, [bool]$show = $true) {
    # VeilForm (defined above) is already click-through, focus-free and
    # hidden from Alt+Tab by construction.
    $look = Get-VeilLook
    $f = New-Object ScreenTint.VeilForm
    $f.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
    $f.StartPosition   = [System.Windows.Forms.FormStartPosition]::Manual
    $f.ShowInTaskbar   = $false
    $f.Text            = 'ScreenTint overlay'
    $f.BackColor       = $look.color     # born in the right color, so a
    $f.Opacity         = $look.opacity   # rebuild never flashes black
    $f.TopMost         = $true
    $f.Bounds          = $bounds
    $f.Tag             = $bounds         # where it belongs (the upkeep checks this)
    $null = $f.Handle   # create the window now so we can set the extras below

    # Exclude the veil from screenshots & screen sharing (Win10 2004+),
    # so captures of your screen come out clean and untinted.
    $null = [ScreenTint.Native]::SetWindowDisplayAffinity($f.Handle, 0x11)

    # Two compositor settings (DWM) that keep the veil steady while you
    # switch between tasks:
    #   3  = no fade-in/fade-out animation, so a repair is instant
    #   12 = stay put during "peek" (hovering taskbar thumbnails or the
    #        Show-desktop corner, holding Alt+Tab), which otherwise
    #        fades every other window - the veil included - away
    $one = 1
    try { $null = [ScreenTint.Native]::DwmSetWindowAttribute($f.Handle, 3,  [ref]$one, 4) } catch {}
    try { $null = [ScreenTint.Native]::DwmSetWindowAttribute($f.Handle, 12, [ref]$one, 4) } catch {}

    Set-VeilAlpha $f
    if ($show -and $script:S.enabled) { $f.Show() }
    $f.Bounds = $bounds   # re-assert exact bounds after Show
    return $f
}

function Get-VeilAlphaWanted($f) {
    [int][Math]::Max(0, [Math]::Min(255, [int]($f.Opacity * 255)))
}

function Set-VeilAlpha($f) {
    # Re-states the see-through level directly to Windows (LWA_ALPHA).
    $null = [ScreenTint.Native]::SetLayeredWindowAttributes($f.Handle, 0, [byte](Get-VeilAlphaWanted $f), 2)
}

function Get-LayoutSignature {
    ([ScreenTint.Displays]::All() | ForEach-Object { $_.Device + '=' + $_.Bounds.ToString() }) -join '|'
}

function Rebuild-Overlays([string]$why = 'layout') {
    # Fresh veil windows. The new ones are built hidden and already in
    # the right color; then the old ones are hidden and the new ones
    # shown back to back, so there's no untinted gap and no moment of
    # double tint. If anything fails part-way, the old veil is put back.
    $mons = @([ScreenTint.Displays]::All())
    if ($mons.Count -eq 0) {
        # Windows is mid-change and reports no displays: keep the current
        # veil and try again shortly.
        Write-Log "rebuild ($why) postponed: Windows reports no displays"
        if ($script:RebuildAt -eq [DateTime]::MinValue) { $script:RebuildAt = [DateTime]::UtcNow.AddSeconds(2) }
        return
    }
    Write-Log ("rebuild ($why): " + (($mons | ForEach-Object { $_.Device + ' ' + $_.Bounds.Width + 'x' + $_.Bounds.Height + ' at ' + $_.Bounds.X + ',' + $_.Bounds.Y }) -join '; '))
    try { Save-OriginalRamps } catch {}   # capture curves for any newly-arrived display
    $old = $script:Overlays
    $new = @()
    try {
        foreach ($m in $mons) { $new += New-Overlay $m.Bounds $false }
        foreach ($o in $old) { try { $o.Visible = $false } catch {} }
        if ($script:S.enabled) { foreach ($o in $new) { $o.Show() } }
    } catch {
        Write-Log ("rebuild ($why) failed, keeping the old veil: " + $_.Exception.Message)
        foreach ($o in $new) { try { $o.Close(); $o.Dispose() } catch {} }
        if ($script:S.enabled) { foreach ($o in $old) { try { $o.Visible = $true } catch {} } }
        if ($script:RebuildAt -eq [DateTime]::MinValue) { $script:RebuildAt = [DateTime]::UtcNow.AddSeconds(2) }
        return
    }
    $script:Overlays = $new
    $script:LastLayout = Get-LayoutSignature
    try {
        Apply-Tint
        Raise-Veil       # keep the settings panel above its veil
    } finally {
        foreach ($o in $old) { try { $o.Close(); $o.Dispose() } catch {} }
    }
}

# --- Self-healing after system changes -------------------------------
# Plugging in the charger, waking, unlocking or a display mode change can
# make Windows or the graphics driver drop the veil or reset the blue
# cut - sometimes many seconds AFTER announcing the change. So each
# announcement books five repairs: after 0.4, 2, 5, 10 and 20 seconds.
function Request-Heal {
    $now = [DateTime]::UtcNow
    $script:HealAt.Clear()      # a new announcement restarts the series
    foreach ($sec in @(0.4, 2, 5, 10, 20)) { $script:HealAt.Add($now.AddSeconds($sec)) }
}

function Get-SystemEventName([int]$msg, [int]$code) {
    switch ($msg) {
        0x007E { 'display mode changed' }
        0x031E { 'compositor restarted' }
        0x0218 { switch ($code) { 0x0A { 'power status changed' } 0x07 { 'resumed from sleep' } 0x12 { 'resumed (automatic)' } default { "power event $code" } } }
        0x02B1 { switch ($code) { 0x1 { 'console connected' } 0x8 { 'unlocked' } default { "session event $code" } } }
        default { "message $msg/$code" }
    }
}

function On-SystemChanged([int]$msg, [int]$code) {
    $name = Get-SystemEventName $msg $code
    if ($msg -eq 0x0218 -and $code -eq 0x0A) {
        # "Power status changed" also arrives for small battery-level
        # steps; only a real charger plug/unplug needs a repair.
        $line = "$([System.Windows.Forms.SystemInformation]::PowerStatus.PowerLineStatus)"
        if ($line -eq $script:LastPowerLine) { Write-Log "event: $name (battery level only, ignored)"; return }
        Write-Log "event: $name - charger $($script:LastPowerLine) -> $line"
        $script:LastPowerLine = $line
    } else {
        Write-Log "event: $name"
    }
    Request-Heal
    # A display mode change (e.g. the refresh rate switching when the
    # charger goes in) freezes the whole desktop for a moment and is
    # announced only once it's over - so repair right now, without
    # waiting for the timer.
    if ($msg -eq 0x007E -or $msg -eq 0x0218) {
        try { Soft-Heal } catch { Write-Log ('immediate repair failed: ' + $_.Exception.Message) }
    }
}

function Soft-Heal {
    # Repair in place: hide and re-show each veil window (exactly what
    # toggling "Filter on" did by hand - instant now that the fade
    # animation is off), re-state its see-through level, have it repaint,
    # put it back on top - and re-apply the blue cut.
    if (-not $script:S.enabled) { return }
    Write-Log 'repair: re-showing the veil and re-applying the blue cut'
    if (-not $script:DialogOpen) {   # leave the color picker uncovered
        foreach ($o in $script:Overlays) {
            if ($o -and -not $o.IsDisposed) {
                Reshow-Form $o
                $o.Refresh()
            }
        }
        Raise-Veil
    }
    $p = $script:S[(Get-ActiveProfileName)]
    if ((Clamp-Blue ([int]$p.blue)) -gt 0) { Apply-Gamma ([int]$p.blue) }
    Write-VeilState
}

function Run-DueHeals {
    $now = [DateTime]::UtcNow
    if ($script:HealAt.Count -gt 0) {
        $due = $false
        for ($i = $script:HealAt.Count - 1; $i -ge 0; $i--) {
            if ($script:HealAt[$i] -le $now) { $script:HealAt.RemoveAt($i); $due = $true }
        }
        if ($due) { Soft-Heal }
    }
    if ($script:RebuildAt -ne [DateTime]::MinValue -and $script:RebuildAt -le $now) {
        $script:RebuildAt = [DateTime]::MinValue
        $script:GuardFails = 0
        $script:LastRebuild = $now
        Rebuild-Overlays 'retry'
    }
}

function Upkeep-Veil {
    # Every 2 s, a quiet look at each veil window for damage the guard
    # can't see: lost click-through/see-through styles, a changed
    # see-through level, or being moved/resized. Each is fixed on the
    # spot (and noted in the diagnostics log, if it's on).
    if (-not $script:S.enabled -or $script:DialogOpen) { return }
    $need = 0x20 -bor 0x80 -bor 0x08000000 -bor 0x00080000
    $n = 0
    foreach ($o in $script:Overlays) {
        $n++
        if (-not $o -or $o.IsDisposed) { continue }
        $h = $o.Handle
        $ex = [ScreenTint.Native]::GetWindowLong($h, -20)
        if (($ex -band $need) -ne $need) {
            Write-Log ('upkeep: veil {0} had lost window styles (0x{1:X}) - restored' -f $n, $ex)
            $null = [ScreenTint.Native]::SetWindowLong($h, -20, ($ex -bor $need))
            Set-VeilAlpha $o
        }
        $want = Get-VeilAlphaWanted $o
        $have = [ScreenTint.Guard]::Alpha($h)
        if ($have -ne $want) {
            Write-Log "upkeep: veil $n see-through level was $have, should be $want - restored"
            Set-VeilAlpha $o
        }
        if ($o.Tag -is [System.Drawing.Rectangle]) {
            $r = [ScreenTint.Guard]::Rect($h)
            if ($r -ne $o.Tag) {
                Write-Log "upkeep: veil $n was at $r, should be at $($o.Tag) - moved back"
                $o.Bounds = $o.Tag
            }
        }
    }
}

function Apply-Tint {
    $name = Get-ActiveProfileName
    $p    = $script:S[$name]
    $c    = ColorFromHex $p.color
    $op   = (Clamp-Intensity ([int]$p.intensity)) / 100.0
    foreach ($o in $script:Overlays) {
        if ($o -and -not $o.IsDisposed) {
            $o.BackColor = $c
            $o.Opacity   = $op
            $o.Visible   = [bool]$script:S.enabled
            if ($o.Visible) { Set-VeilAlpha $o }
        }
    }
    if ($script:S.enabled -and (Clamp-Blue ([int]$p.blue)) -gt 0) { Apply-Gamma ([int]$p.blue) }
    else { Restore-Ramps }
    $script:LastActive = $name
    Update-TrayIcon
    Sync-Ui
}

# --- Keeping the veil visible ----------------------------------------
# Windows sometimes lets another app's always-on-top window slide over
# the veil, or "cloaks" (stops drawing) it - e.g. around full-screen or
# virtual-desktop changes. The guard spots both and repairs them, so
# you never have to flick "Filter on" off and on.
function Raise-Form($f) {
    # HWND_TOPMOST = -1; NOMOVE|NOSIZE|NOACTIVATE = 0x13
    $null = [ScreenTint.Native]::SetWindowPos($f.Handle, [IntPtr](-1), 0, 0, 0, 0, 0x13)
}

function Raise-Veil {
    foreach ($o in $script:Overlays) {
        if ($o -and -not $o.IsDisposed -and $o.Visible) { Raise-Form $o }
    }
    # Keep the settings panel readable above its own veil.
    if ($script:SF -and $script:SF.Visible) { Raise-Form $script:SF }
}

function Reshow-Form($f) {
    # Hide, show again (never taking focus), re-state the see-through
    # level, go on top (SWP_SHOWWINDOW|NOACTIVATE|NOMOVE|NOSIZE = 0x53).
    # Both steps land within one screen refresh, and the fade animation
    # is off, so this doesn't blink.
    $f.Visible = $false
    $f.Visible = $true
    Set-VeilAlpha $f
    $null = [ScreenTint.Native]::SetWindowPos($f.Handle, [IntPtr](-1), 0, 0, 0, 0, 0x53)
}

function Reshow-Veil {
    # Tray menu "Bring the tint back": the strongest repair, done at once -
    # a fresh veil (swapped in without a gap) and the blue cut re-applied.
    Write-Log 'tray: Bring the tint back'
    $script:GuardFails = 0
    $script:LastRebuild = [DateTime]::UtcNow
    Rebuild-Overlays 'tray'
    Write-VeilState
}

function Guard-Veil {
    $now = [DateTime]::UtcNow
    # A long gap between checks means the PC slept or was locked;
    # windows can come back from that undrawn, so book repairs.
    $gap = ($now - $script:LastGuard).TotalSeconds
    if ($gap -gt 5) { Write-Log ('guard: {0:N0} s gap (sleep, lock or a busy PC)' -f $gap); Request-Heal }
    $script:LastGuard = $now
    if (-not $script:S.enabled -or $script:DialogOpen) { $script:GuardFails = 0; return }
    $broken = @(); $covered = $false
    $n = 0
    foreach ($o in $script:Overlays) {
        $n++
        if (-not $o -or $o.IsDisposed) { continue }
        # The filter is on, so every veil window should be showing; a
        # hidden one counts as broken too.
        $code = if (-not $o.Visible) { 2 } else { [ScreenTint.Guard]::Check($o.Handle, $script:Friends) }
        if ($code -eq 2)     { $broken += $o; Write-Log ("guard: veil $n hidden or cloaked - " + [ScreenTint.Guard]::Describe($o.Handle)) }
        elseif ($code -eq 1) { $covered = $true }
    }
    if ($broken.Count -gt 0) {
        $script:GuardFails++
        if ($script:GuardFails -ge 2 -and ($now - $script:LastRebuild).TotalSeconds -gt 5) {
            # Re-showing didn't stick -> fresh windows, which Windows
            # always draws on the desktop you're looking at.
            $script:GuardFails = 0
            $script:LastRebuild = $now
            Rebuild-Overlays 'guard'
        } else {
            foreach ($o in $broken) { Reshow-Form $o }
            Raise-Veil
        }
        return
    }
    $script:GuardFails = 0
    if ($covered) { Raise-Veil }
}

# --- Diagnostics log (off unless you turn it on) ---------------------
# Tray > "Diagnostics log". Writes plain-text lines to ScreenTint-log.txt
# beside this script: what Windows announced, what was repaired, and the
# veil windows' own state. Nothing about other windows or your screen.
function Write-Log([string]$msg) {
    if (-not $script:S.diagnostics) { return }
    try {
        if ((Test-Path $script:LogPath) -and (Get-Item $script:LogPath).Length -gt 1MB) {
            Move-Item -Path $script:LogPath -Destination ($script:LogPath -replace '\.txt$', '.old.txt') -Force
        }
        Add-Content -Path $script:LogPath -Value ((Get-Date).ToString('yyyy-MM-dd HH:mm:ss.fff') + '  ' + $msg) -Encoding UTF8
    } catch { }
}

function Write-VeilState {
    if (-not $script:S.diagnostics) { return }
    $p = $script:S[(Get-ActiveProfileName)]
    Write-Log ('state: filter {0}, charger {1}, tint {2}% {3}, blue cut {4}%' -f `
        $(if ($script:S.enabled) { 'on' } else { 'off' }), $script:LastPowerLine, $p.intensity, $p.color, $p.blue)
    $n = 0
    foreach ($o in $script:Overlays) {
        $n++
        if (-not $o -or $o.IsDisposed) { Write-Log "  veil ${n}: gone"; continue }
        Write-Log ("  veil ${n}: " + [ScreenTint.Guard]::Describe($o.Handle))
    }
    foreach ($d in @($script:WantRamps.Keys)) {
        $ok = [ScreenTint.Native]::GammaHolds($d, $script:WantRamps[$d], 1024)
        Write-Log ("  blue cut on ${d}: " + $(if ($ok) { 'in place' } else { 'NOT in place' }))
    }
}

function Toggle-Diagnostics {
    $script:S.diagnostics = -not $script:S.diagnostics
    Save-Settings
    if ($script:MenuDiag) { $script:MenuDiag.Checked = [bool]$script:S.diagnostics }
    if ($script:S.diagnostics) {
        Write-Log '---- diagnostics log turned on (ScreenTint v2.4) ----'
        Write-Log ('displays: ' + (Get-LayoutSignature))
        Write-VeilState
    }
}

# --- Tray icon -------------------------------------------------------
function Update-TrayIcon {
    if (-not $script:Tray) { return }
    $name = Get-ActiveProfileName
    $p    = $script:S[$name]
    $bmp  = New-Object System.Drawing.Bitmap 16, 16
    $g    = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    if ($script:S.enabled) {
        $br = New-Object System.Drawing.SolidBrush (ColorFromHex $p.color)
        $g.FillEllipse($br, 1, 1, 13, 13)
        $g.DrawEllipse([System.Drawing.Pens]::DimGray, 1, 1, 13, 13)
        $br.Dispose()
    } else {
        $pen = New-Object System.Drawing.Pen ([System.Drawing.Color]::Gray), 2
        $g.DrawEllipse($pen, 2, 2, 11, 11)
        $pen.Dispose()
    }
    $g.Dispose()
    $h = $bmp.GetHicon()
    $script:Tray.Icon = [System.Drawing.Icon]::FromHandle($h)
    if ($script:PrevIconH -ne [IntPtr]::Zero) { $null = [ScreenTint.Native]::DestroyIcon($script:PrevIconH) }
    $script:PrevIconH = $h
    $bmp.Dispose()
    $state = if ($script:S.enabled) { '{0}: {1}% tint, {2}% blue cut' -f $name, $p.intensity, $p.blue } else { 'off' }
    $script:Tray.Text = 'ScreenTint - ' + $state
    if ($script:MenuToggle) { $script:MenuToggle.Checked = [bool]$script:S.enabled }
}

# --- Actions ---------------------------------------------------------
function Toggle-Filter {
    $script:S.enabled = -not $script:S.enabled
    Write-Log ('filter turned ' + $(if ($script:S.enabled) { 'on' } else { 'off' }) + ' (hotkey or tray)')
    Save-Settings
    Apply-Tint
}

function Nudge-Intensity([int]$delta) {
    $name = Get-ActiveProfileName
    $script:S[$name].intensity = Clamp-Intensity ([int]$script:S[$name].intensity + $delta)
    Save-Settings
    Apply-Tint
}

function Set-ProfileColor([string]$profile, [string]$hex) {
    $script:S[$profile].color = $hex
    Save-Settings
    Apply-Tint
}

function Set-Autostart([bool]$on) {
    # The app's ONLY registry write: one value under your user's Run key.
    $runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
    try {
        if ($on) {
            $cmd = '"{0}\powershell.exe" -NoProfile -Sta -ExecutionPolicy Bypass -WindowStyle Hidden -File "{1}"' -f $PSHOME, $script:ScriptPath
            Set-ItemProperty -Path $runKey -Name 'ScreenTint' -Value $cmd
        } else {
            Remove-ItemProperty -Path $runKey -Name 'ScreenTint' -ErrorAction SilentlyContinue
        }
    } catch { }
    $script:S.autostart = $on
    Save-Settings
}

# --- Settings panel --------------------------------------------------
# Built with auto-sizing flow layouts so it fits itself to any DPI,
# Windows text-size setting, or high-contrast theme - nothing clips.
function New-Row {
    $r = New-Object System.Windows.Forms.FlowLayoutPanel
    $r.AutoSize = $true
    $r.AutoSizeMode = [System.Windows.Forms.AutoSizeMode]::GrowAndShrink
    $r.WrapContents = $false
    $r.FlowDirection = [System.Windows.Forms.FlowDirection]::LeftToRight
    $r.Margin = New-Object System.Windows.Forms.Padding 0, 2, 0, 2
    $r
}

function New-AutoLabel([string]$text) {
    $l = New-Object System.Windows.Forms.Label
    $l.Text = $text
    $l.AutoSize = $true
    $l.Margin = New-Object System.Windows.Forms.Padding 3, 7, 3, 3
    $l
}

# --- Panel theme (light / dark) -------------------------------------
function Get-WantDark {
    # High contrast always wins: leave the panel in your chosen system
    # colors so nothing you rely on is overridden.
    if ([System.Windows.Forms.SystemInformation]::HighContrast) { return $false }
    switch ($script:S.panelTheme) {
        'dark'  { return $true }
        'light' { return $false }
        'time'  { return (-not (Is-DayHours)) }   # same day hours as the tint
        default {
            # Windows' own "app mode" switch (Settings > Personalization >
            # Colors). Reading it changes nothing.
            try {
                $v = [Microsoft.Win32.Registry]::GetValue(
                    'HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize',
                    'AppsUseLightTheme', $null)
                return ($null -ne $v -and [int]$v -eq 0)
            } catch { return $false }
        }
    }
}

function Set-ControlTheme($c, [bool]$dark, $P) {
    if ($c.Name -eq 'swatch') { return }   # color swatches keep their color
    if ($c -is [System.Windows.Forms.Button]) {
        if ($dark) {
            $c.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
            $c.FlatAppearance.BorderColor = $P.border
            $c.BackColor = $P.button
        } else {
            $c.FlatStyle = [System.Windows.Forms.FlatStyle]::Standard
            $c.BackColor = [System.Drawing.SystemColors]::Control
            $c.UseVisualStyleBackColor = $true
        }
        $c.ForeColor = $P.fore
    } elseif ($c -is [ScreenTint.ThemePicker]) {
        # Same look the standard dropdown had: dark box with a light
        # outline and light arrow button in dark mode; plain in light mode.
        $sc = [System.Drawing.SystemColors]
        $c.BackColor  = $P.back
        $c.BoxBack    = $P.input
        $c.ForeColor  = $P.fore
        $c.ButtonBack = $sc::Control
        $c.ArrowColor = $sc::ControlText
        $c.BoxBorder  = if ($dark) { $sc::Control } else { $P.border }
        $c.Invalidate()
    } elseif ($c -is [System.Windows.Forms.ComboBox]) {
        $c.FlatStyle = if ($dark) { [System.Windows.Forms.FlatStyle]::Flat } else { [System.Windows.Forms.FlatStyle]::Standard }
        $c.BackColor = $P.input; $c.ForeColor = $P.fore
    } elseif ($c -is [System.Windows.Forms.NumericUpDown]) {
        $c.BorderStyle = if ($dark) { [System.Windows.Forms.BorderStyle]::FixedSingle } else { [System.Windows.Forms.BorderStyle]::Fixed3D }
        $c.BackColor = $P.input; $c.ForeColor = $P.fore
    } elseif ($c -is [ScreenTint.ThinSlider]) {
        $c.TrackColor = $P.border; $c.ThumbColor = $P.fore; $c.TickColor = $P.dim
        $c.Invalidate()
    } elseif ($c -is [System.Windows.Forms.Label]) {
        $c.BackColor = [System.Drawing.Color]::Transparent
        $c.ForeColor = if ($c.Name -eq 'dim') { $P.dim } else { $P.fore }
    } elseif ($c -is [ScreenTint.CuboctaPanel]) {
        # The backdrop: solid panel color with the dim figure on top.
        # High contrast keeps the panel plain.
        $c.BackColor = $P.back; $c.ForeColor = $P.fore
        $c.ShowFigure = -not [System.Windows.Forms.SystemInformation]::HighContrast
    } elseif ($c -is [System.Windows.Forms.FlowLayoutPanel] -or
              $c -is [System.Windows.Forms.CheckBox] -or
              $c -is [System.Windows.Forms.RadioButton]) {
        # rows, check boxes, radio buttons: see-through, so the figure
        # behind them shows
        $c.BackColor = [System.Drawing.Color]::Transparent; $c.ForeColor = $P.fore
    } else {
        # anything else (e.g. the text box inside a number box) can't be
        # see-through - Windows refuses - so it keeps the solid color
        $c.BackColor = $P.back; $c.ForeColor = $P.fore
    }
    foreach ($k in $c.Controls) { Set-ControlTheme $k $dark $P }
}

function Apply-PanelTheme([bool]$dark) {
    if (-not $script:SF -or $script:SF.IsDisposed) { return }
    if ($dark) {
        # Same family of greys Windows 11 uses for its own dark windows.
        $P = @{
            back = ColorFromHex '#202020'; fore = ColorFromHex '#F0F0F0'; dim = ColorFromHex '#A8A8A8'
            button = ColorFromHex '#2F2F2F'; border = ColorFromHex '#5C5C5C'; input = ColorFromHex '#2B2B2B'
        }
    } else {
        $sc = [System.Drawing.SystemColors]
        $P = @{
            back = $sc::Control; fore = $sc::ControlText; dim = $sc::GrayText
            button = $sc::Control; border = $sc::ControlDark; input = $sc::Window
        }
    }
    $script:SF.SuspendLayout()
    try {
        $script:SF.BackColor = $P.back
        $script:SF.ForeColor = $P.fore
        foreach ($c in $script:SF.Controls) { Set-ControlTheme $c $dark $P }
    } finally { $script:SF.ResumeLayout() }
    # Dark title bar (Windows 10 20H1+ / 11): attribute 20, or 19 on
    # older builds. FRAMECHANGED makes Windows repaint it right away.
    $v = [int]$dark
    try {
        if ([ScreenTint.Native]::DwmSetWindowAttribute($script:SF.Handle, 20, [ref]$v, 4) -ne 0) {
            $null = [ScreenTint.Native]::DwmSetWindowAttribute($script:SF.Handle, 19, [ref]$v, 4)
        }
        $null = [ScreenTint.Native]::SetWindowPos($script:SF.Handle, [IntPtr]::Zero, 0, 0, 0, 0, 0x37)
    } catch {}
    $script:SF.Invalidate($true)
    $script:PanelDark = $dark
}

function Update-PanelTheme {
    # Cheap: repaints only when the wanted theme actually changed.
    $want = Get-WantDark
    if ($want -ne $script:PanelDark) { Apply-PanelTheme $want }
}

function Build-SettingsForm {
    $fs = [double]$script:S.panelFontSize
    $SF = New-Object ScreenTint.CompositedForm
    $SF.Text            = 'cubocta-ScreenTint'
    $SF.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedToolWindow
    $SF.StartPosition   = [System.Windows.Forms.FormStartPosition]::CenterScreen
    $SF.AutoSize        = $true
    $SF.AutoSizeMode    = [System.Windows.Forms.AutoSizeMode]::GrowAndShrink
    $SF.TopMost         = $true
    $SF.MaximizeBox     = $false
    $SF.Font            = New-Object System.Drawing.Font 'Segoe UI', ([single]$fs)

    # The stack is the panel's whole client area, and it draws the slow
    # wireframe cuboctahedron behind everything (see CuboctaPanel above).
    $stack = New-Object ScreenTint.CuboctaPanel
    $stack.FlowDirection = [System.Windows.Forms.FlowDirection]::TopDown
    $stack.WrapContents  = $false
    $stack.AutoSize      = $true
    $stack.AutoSizeMode  = [System.Windows.Forms.AutoSizeMode]::GrowAndShrink
    $stack.Padding       = New-Object System.Windows.Forms.Padding 12
    $SF.Controls.Add($stack)

    $tips = New-Object System.Windows.Forms.ToolTip

    # Row: profile selector --------------------------------------------
    $row = New-Row
    $row.Controls.Add((New-AutoLabel 'Editing:'))
    $script:RadDay = New-Object System.Windows.Forms.RadioButton
    $script:RadDay.Text = 'Day'; $script:RadDay.AutoSize = $true
    $row.Controls.Add($script:RadDay)
    $script:RadNight = New-Object System.Windows.Forms.RadioButton
    $script:RadNight.Text = 'Night'; $script:RadNight.AutoSize = $true
    $row.Controls.Add($script:RadNight)
    $script:LblActive = New-AutoLabel ''
    $script:LblActive.Name = 'dim'
    $row.Controls.Add($script:LblActive)
    $stack.Controls.Add($row)

    $profHandler = {
        if ($script:UiSync) { return }
        $script:EditProfile = if ($script:RadNight.Checked) { 'night' } else { 'day' }
        $script:S.manualProfile = $script:EditProfile
        Save-Settings
        Apply-Tint
    }
    $script:RadDay.add_CheckedChanged($profHandler)
    $script:RadNight.add_CheckedChanged($profHandler)

    # Row: color swatches ----------------------------------------------
    $row = New-Row
    $sw = [int][Math]::Max(34, $fs * 3.6)
    foreach ($pr in $Presets) {
        $b = New-Object System.Windows.Forms.Button
        $b.Size = New-Object System.Drawing.Size $sw, $sw
        $b.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
        $b.FlatAppearance.BorderColor = [System.Drawing.Color]::DimGray
        $b.BackColor = ColorFromHex $pr.hex
        $tips.SetToolTip($b, $pr.name)
        $b.Tag = $pr.hex
        $b.Name = 'swatch'
        $b.add_Click({ param($s, $e) Set-ProfileColor $script:EditProfile ([string]$s.Tag) })
        $row.Controls.Add($b)
    }
    $bCustom = New-Object System.Windows.Forms.Button
    $bCustom.AutoSize = $true; $bCustom.Text = 'More...'
    $tips.SetToolTip($bCustom, 'Pick any color')
    $bCustom.add_Click({
        $dlg = New-Object System.Windows.Forms.ColorDialog
        $dlg.FullOpen = $true
        $dlg.Color = ColorFromHex $script:S[$script:EditProfile].color
        $script:DialogOpen = $true
        try {
            if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
                Set-ProfileColor $script:EditProfile (HexFromColor $dlg.Color)
            }
        } finally {
            $script:DialogOpen = $false
            $dlg.Dispose()
        }
    })
    $row.Controls.Add($bCustom)
    $stack.Controls.Add($row)

    # Rows: tint slider ------------------------------------------------
    $row = New-Row
    $row.Controls.Add((New-AutoLabel 'Tint strength'))
    $script:LblTintPct = New-AutoLabel ''
    $script:LblTintPct.Name = 'dim'
    $row.Controls.Add($script:LblTintPct)
    $stack.Controls.Add($row)

    $script:TintSlider = New-Object ScreenTint.ThinSlider
    $script:TintSlider.AccessibleName = 'Tint strength'
    $script:TintSlider.Width = [int]($fs * 30)
    $script:TintSlider.Minimum = 0; $script:TintSlider.Maximum = $MaxIntensity
    $script:TintSlider.TickFrequency = 5; $script:TintSlider.SmallChange = 1; $script:TintSlider.LargeChange = 5
    $script:TintSlider.add_ValueChanged({
        if ($script:UiSync) { return }
        $script:S[$script:EditProfile].intensity = $script:TintSlider.Value
        Save-Settings
        Apply-Tint
    })
    $stack.Controls.Add($script:TintSlider)

    # Rows: blue-light slider ------------------------------------------
    $row = New-Row
    $row.Controls.Add((New-AutoLabel 'Blue-light cut'))
    $script:LblBluePct = New-AutoLabel ''
    $script:LblBluePct.Name = 'dim'
    $row.Controls.Add($script:LblBluePct)
    $stack.Controls.Add($row)

    $script:BlueSlider = New-Object ScreenTint.ThinSlider
    $script:BlueSlider.AccessibleName = 'Blue-light cut'
    $script:BlueSlider.Width = [int]($fs * 30)
    $script:BlueSlider.Minimum = 0; $script:BlueSlider.Maximum = 100
    $script:BlueSlider.TickFrequency = 10; $script:BlueSlider.SmallChange = 5; $script:BlueSlider.LargeChange = 10
    $script:BlueSlider.add_ValueChanged({
        if ($script:UiSync) { return }
        $script:S[$script:EditProfile].blue = $script:BlueSlider.Value
        Save-Settings
        Apply-Tint
    })
    $stack.Controls.Add($script:BlueSlider)

    # Row: on/off ------------------------------------------------------
    $script:ChkOn = New-Object System.Windows.Forms.CheckBox
    $script:ChkOn.Text = 'Filter on'; $script:ChkOn.AutoSize = $true
    $script:ChkOn.add_CheckedChanged({
        if ($script:UiSync) { return }
        $script:S.enabled = $script:ChkOn.Checked
        Save-Settings
        Apply-Tint
    })
    $stack.Controls.Add($script:ChkOn)

    # Row: schedule ----------------------------------------------------
    $row = New-Row
    $script:ChkSched = New-Object System.Windows.Forms.CheckBox
    $script:ChkSched.Text = 'Auto day/night'; $script:ChkSched.AutoSize = $true
    $script:ChkSched.add_CheckedChanged({
        if ($script:UiSync) { return }
        $script:S.schedule.enabled = $script:ChkSched.Checked
        Save-Settings
        Apply-Tint
    })
    $row.Controls.Add($script:ChkSched)
    $row.Controls.Add((New-AutoLabel 'day from'))
    $script:NumFrom = New-Object System.Windows.Forms.NumericUpDown
    $script:NumFrom.Width = [int]($fs * 5); $script:NumFrom.Minimum = 0; $script:NumFrom.Maximum = 23
    $script:NumFrom.add_ValueChanged({
        if ($script:UiSync) { return }
        $script:S.schedule.dayFrom = [int]$script:NumFrom.Value
        Save-Settings
        Apply-Tint
    })
    $row.Controls.Add($script:NumFrom)
    $row.Controls.Add((New-AutoLabel 'to'))
    $script:NumTo = New-Object System.Windows.Forms.NumericUpDown
    $script:NumTo.Width = [int]($fs * 5); $script:NumTo.Minimum = 0; $script:NumTo.Maximum = 24
    $script:NumTo.add_ValueChanged({
        if ($script:UiSync) { return }
        $script:S.schedule.dayTo = [int]$script:NumTo.Value
        Save-Settings
        Apply-Tint
    })
    $row.Controls.Add($script:NumTo)
    $stack.Controls.Add($row)

    # Row: panel theme -------------------------------------------------
    $row = New-Row
    $row.Controls.Add((New-AutoLabel 'Panel theme:'))
    $script:CmbTheme = New-Object ScreenTint.ThemePicker   # drawn in-app, so it can't blink
    $script:CmbTheme.AccessibleName = 'Panel theme'
    $script:CmbTheme.Width = [int]($fs * 13)
    foreach ($t in $ThemeChoices) { $null = $script:CmbTheme.Items.Add($t.label) }
    $tips.SetToolTip($script:CmbTheme, 'Match Windows follows your light/dark app mode; By time of day is light during the day hours above')
    $script:CmbTheme.add_SelectedIndexChanged({
        if ($script:UiSync -or $script:CmbTheme.SelectedIndex -lt 0) { return }
        $script:S.panelTheme = $ThemeChoices[$script:CmbTheme.SelectedIndex].key
        Save-Settings
        Sync-Ui
        Update-PanelTheme
    })
    $row.Controls.Add($script:CmbTheme)
    $script:LblThemeHint = New-AutoLabel '(light during day hours)'
    $script:LblThemeHint.Name = 'dim'
    $script:LblThemeHint.Visible = ($script:S.panelTheme -eq 'time')
    $row.Controls.Add($script:LblThemeHint)
    $stack.Controls.Add($row)

    # Row: autostart ---------------------------------------------------
    $script:ChkAuto = New-Object System.Windows.Forms.CheckBox
    $script:ChkAuto.Text = 'Start with Windows'; $script:ChkAuto.AutoSize = $true
    $script:ChkAuto.add_CheckedChanged({
        if ($script:UiSync) { return }
        Set-Autostart $script:ChkAuto.Checked
    })
    $stack.Controls.Add($script:ChkAuto)

    # Rows: hints ------------------------------------------------------
    $script:LblKeys = New-AutoLabel ''
    $script:LblKeys.Name = 'dim'
    $stack.Controls.Add($script:LblKeys)

    $lblNote = New-AutoLabel 'Panel size, hotkeys: edit settings.json, then tray > Reload.'
    $lblNote.Name = 'dim'
    $stack.Controls.Add($lblNote)

    # Closing the panel hides it; the app lives in the tray.
    $SF.add_FormClosing({
        param($s, $e)
        if ($e.CloseReason -eq [System.Windows.Forms.CloseReason]::UserClosing) {
            $e.Cancel = $true
            $s.Hide()
        }
    })

    return $SF
}

function Sync-Ui {
    if (-not $script:SF -or -not $script:SF.Visible) { return }
    $script:UiSync = $true
    try {
        if ($script:EditProfile -eq 'night') { $script:RadNight.Checked = $true } else { $script:RadDay.Checked = $true }
        $script:LblActive.Text = '(active now: ' + (Get-ActiveProfileName) + ')'
        $ti = Clamp-Intensity ([int]$script:S[$script:EditProfile].intensity)
        $bl = Clamp-Blue ([int]$script:S[$script:EditProfile].blue)
        $script:TintSlider.Value = $ti
        $script:BlueSlider.Value = $bl
        $script:LblTintPct.Text  = ('{0}%  ({1})' -f $ti, $RecommendedText)
        $script:LblBluePct.Text  = ('{0}%' -f $bl)
        $script:ChkOn.Checked    = [bool]$script:S.enabled
        $script:ChkSched.Checked = [bool]$script:S.schedule.enabled
        $script:NumFrom.Value    = [int]$script:S.schedule.dayFrom
        $script:NumTo.Value      = [int]$script:S.schedule.dayTo
        $script:ChkAuto.Checked  = [bool]$script:S.autostart
        $ti = 0
        for ($i = 0; $i -lt $ThemeChoices.Count; $i++) { if ($ThemeChoices[$i].key -eq $script:S.panelTheme) { $ti = $i } }
        $script:CmbTheme.SelectedIndex = $ti
        $script:LblThemeHint.Visible = ($script:S.panelTheme -eq 'time')
        $script:LblKeys.Text     = ('Hotkeys:  {0} = on/off      {1} / {2} = tint' -f `
            $script:S.hotkeys.toggle, $script:S.hotkeys.up, $script:S.hotkeys.down)
    } finally {
        $script:UiSync = $false
    }
}

function Show-Settings {
    $script:EditProfile = Get-ActiveProfileName
    Update-PanelTheme           # paint the right theme before it appears
    $script:SF.Show()
    Sync-Ui
    $script:SF.Activate()
}

function Reload-Everything {
    Load-Settings
    Register-Hotkeys
    $wasVisible = $script:SF -and $script:SF.Visible
    try { $script:SF.Dispose() } catch {}
    $script:SF = Build-SettingsForm
    $script:PanelDark = $null   # new panel: theme not painted yet
    Apply-Tint
    if ($wasVisible) { Show-Settings }
}

# --- Shutdown --------------------------------------------------------
function Stop-App {
    Write-Log 'exit'
    try { foreach ($id in 1..3) { $null = [ScreenTint.Native]::UnregisterHotKey($script:HK.Handle, $id) } } catch {}
    try { $null = [ScreenTint.Native]::WTSUnRegisterSessionNotification($script:HK.Handle) } catch {}
    try { $script:Timer.Stop() } catch {}
    try { $script:HK.Dispose() } catch {}
    try { Restore-Ramps } catch {}
    try { $script:Tray.Visible = $false; $script:Tray.Dispose() } catch {}
    foreach ($o in $script:Overlays) { try { $o.Close(); $o.Dispose() } catch {} }
    Save-Settings
    [System.Windows.Forms.Application]::Exit()
}

# =====================================================================
#  Main
# =====================================================================
try {
    # Only one copy at a time.
    $script:Mutex = New-Object System.Threading.Mutex($false, 'Local\ScreenTintSingleInstance')
    $haveLock = $false
    try { $haveLock = $script:Mutex.WaitOne(0, $false) } catch { $haveLock = $true }
    if (-not $haveLock) {
        $null = [System.Windows.Forms.MessageBox]::Show('ScreenTint is already running - look for its colored dot in the system tray.', 'ScreenTint')
        exit
    }

    Load-Settings

    # Tray icon + menu
    $script:Tray = New-Object System.Windows.Forms.NotifyIcon
    $menu = New-Object System.Windows.Forms.ContextMenuStrip
    $miOpen = $menu.Items.Add('Open settings')
    $miOpen.add_Click({ Show-Settings })
    $script:MenuToggle = $menu.Items.Add('Filter on')
    $script:MenuToggle.add_Click({ Toggle-Filter })
    $miReshow = $menu.Items.Add('Bring the tint back')
    $miReshow.add_Click({ Reshow-Veil })
    $miReload = $menu.Items.Add('Reload settings.json')
    $miReload.add_Click({ Reload-Everything })
    $miReset = $menu.Items.Add('Reset display colors')
    $miReset.add_Click({ Reset-Gamma })
    $script:MenuDiag = $menu.Items.Add('Diagnostics log (ScreenTint-log.txt)')
    $script:MenuDiag.Checked = [bool]$script:S.diagnostics
    $script:MenuDiag.add_Click({ Toggle-Diagnostics })
    $null = $menu.Items.Add('-')
    $miExit = $menu.Items.Add('Exit ScreenTint')
    $miExit.add_Click({ Stop-App })
    $script:Tray.ContextMenuStrip = $menu
    $script:Tray.add_MouseUp({
        param($s, $e)
        if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) { Show-Settings }
    })
    $script:Tray.Visible = $true

    # Settings panel (hidden until asked for)
    $script:SF = Build-SettingsForm

    # The filter itself
    $script:LastPowerLine = "$([System.Windows.Forms.SystemInformation]::PowerStatus.PowerLineStatus)"
    Write-Log '---- ScreenTint v2.4 started ----'
    Rebuild-Overlays 'start'

    # Hotkeys (configurable in settings.json)
    $script:HK = New-Object ScreenTint.HotkeyWindow
    Register-Hotkeys
    $script:HK.add_Pressed([System.Action[int]]{
        param($id)
        switch ($id) {
            1 { Toggle-Filter }
            2 { Nudge-Intensity 5 }
            3 { Nudge-Intensity -5 }
        }
    })

    # Self-healing: when Windows announces a charger plug/unplug, wake,
    # unlock, display mode change or compositor restart, book repairs.
    # (Unlock news needs this one opt-in; 0 = this session only.)
    try { $null = [ScreenTint.Native]::WTSRegisterSessionNotification($script:HK.Handle, 0) } catch {}
    $script:HK.add_SystemChanged([System.Action[int, int]]{
        param($msg, $code)
        On-SystemChanged $msg $code
    })

    # Maintenance timer (every 0.5 s): keep the veil visible and on top
    # (the guard), run any booked self-heals, follow monitor changes,
    # switch day/night on schedule, follow the panel theme, check every
    # 2 s that the blue cut is still in place, and every 15 s re-apply it
    # anyway in case Night Light or a game overwrote it unnoticed.
    $script:Timer = New-Object System.Windows.Forms.Timer
    $script:Timer.Interval = 500
    $script:Timer.add_Tick({
        try {
            $script:TickN++
            if ((Get-LayoutSignature) -ne $script:LastLayout) { Rebuild-Overlays 'display layout changed'; return }
            if ((Get-ActiveProfileName) -ne $script:LastActive) { Apply-Tint; return }
            Run-DueHeals
            Guard-Veil
            if (($script:TickN % 4) -eq 0 -and $script:S.enabled) { Check-Gamma }
            if (($script:TickN % 4) -eq 2) { Upkeep-Veil }
            if (($script:TickN % 60) -eq 0) { Write-VeilState }   # every 30 s, only if the log is on
            if (($script:TickN % 4) -eq 0 -and $script:SF -and $script:SF.Visible) { Update-PanelTheme }
            if (($script:TickN % 30) -eq 0 -and $script:S.enabled) {
                $p = $script:S[(Get-ActiveProfileName)]
                if ((Clamp-Blue ([int]$p.blue)) -gt 0) { Apply-Gamma ([int]$p.blue) }
            }
        } catch {
            # Never let one hiccup stop the timer; note it if the log is on.
            Write-Log ('error (line {0}): {1}' -f $_.InvocationInfo.ScriptLineNumber, $_.Exception.Message)
        }
    })
    $script:LastGuard = [DateTime]::UtcNow
    $script:Timer.Start()

    # Keep the autostart entry in sync (also heals the path after the
    # folder holding this script is moved or renamed).
    if ($script:S.autostart) { Set-Autostart $true }

    # Hand control to the Windows message loop until Exit is chosen.
    $ctx = New-Object System.Windows.Forms.ApplicationContext
    [System.Windows.Forms.Application]::Run($ctx)
}
catch {
    $msg = "ScreenTint hit an unexpected error and will close:`r`n`r`n" + $_.Exception.Message
    try { Restore-Ramps } catch {}
    try { $null = [System.Windows.Forms.MessageBox]::Show($msg, 'ScreenTint') } catch { Write-Host $msg }
}
