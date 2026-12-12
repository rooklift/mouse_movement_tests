# Mouse movement test
#
# Records every movement report Windows receives from the mouse for a set time
# and measures how regularly they arrive. A mouse polled 1000 times a second
# should deliver one report per millisecond while it is moving briskly; a link
# that is corrupting data shows up as reports that never arrive.
#
# It only listens. It changes nothing on the PC. Results go in the "results"
# folder next to this script.
param(
	[string]$label = "",
	[int]$seconds = 30,
	[switch]$self_test,
	[switch]$no_prompt
)

$ErrorActionPreference = "Stop"

if (-not ("mouse_recorder" -as [type])) {
	Add-Type -TypeDefinition @"
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Threading;

public static class mouse_recorder {
	const uint WM_INPUT = 0x00FF;
	const uint RIDEV_REMOVE = 0x00000001;
	const uint RIDEV_INPUTSINK = 0x00000100;
	const uint RID_INPUT = 0x10000003;
	const uint RIM_TYPEMOUSE = 0;
	const uint PM_REMOVE = 1;
	const uint QS_ALLINPUT = 0x04FF;
	const uint MWMO_INPUTAVAILABLE = 0x0004;
	const ushort MOUSE_MOVE_ABSOLUTE = 1;

	[StructLayout(LayoutKind.Sequential)]
	struct RAWINPUTDEVICE { public ushort usage_page; public ushort usage; public uint flags; public IntPtr hwnd; }

	[StructLayout(LayoutKind.Sequential)]
	struct RAWINPUTHEADER { public uint type; public uint size; public IntPtr device; public IntPtr wparam; }

	[StructLayout(LayoutKind.Sequential)]
	struct RAWMOUSE { public ushort flags; public uint buttons; public uint raw_buttons; public int last_x; public int last_y; public uint extra; }

	[StructLayout(LayoutKind.Sequential)]
	struct RAWINPUT { public RAWINPUTHEADER header; public RAWMOUSE mouse; }

	[StructLayout(LayoutKind.Sequential)]
	struct MSG { public IntPtr hwnd; public uint message; public IntPtr wparam; public IntPtr lparam; public uint time; public int pt_x; public int pt_y; }

	[StructLayout(LayoutKind.Sequential)]
	struct MOUSEINPUT { public int dx; public int dy; public uint mouse_data; public uint flags; public uint time; public IntPtr extra; }

	[StructLayout(LayoutKind.Sequential)]
	struct INPUT { public uint type; public MOUSEINPUT mi; }

	delegate IntPtr wnd_proc_delegate(IntPtr hwnd, uint msg, IntPtr wparam, IntPtr lparam);

	[StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
	struct WNDCLASS {
		public uint style; public wnd_proc_delegate wnd_proc; public int cls_extra; public int wnd_extra;
		public IntPtr instance; public IntPtr icon; public IntPtr cursor; public IntPtr background;
		public string menu_name; public string class_name;
	}

	[DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern ushort RegisterClassW(ref WNDCLASS wc);
	[DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern IntPtr CreateWindowExW(uint ex_style, string class_name, string window_name, uint style, int x, int y, int w, int h, IntPtr parent, IntPtr menu, IntPtr instance, IntPtr param);
	[DllImport("user32.dll")] static extern IntPtr DefWindowProcW(IntPtr hwnd, uint msg, IntPtr wparam, IntPtr lparam);
	[DllImport("user32.dll")] static extern bool DestroyWindow(IntPtr hwnd);
	[DllImport("user32.dll", SetLastError = true)] static extern bool RegisterRawInputDevices(RAWINPUTDEVICE[] devices, uint count, uint size);
	[DllImport("user32.dll")] static extern uint GetRawInputData(IntPtr raw_input, uint command, out RAWINPUT data, ref uint size, uint header_size);
	[DllImport("user32.dll")] static extern bool PeekMessageW(out MSG msg, IntPtr hwnd, uint min, uint max, uint remove);
	[DllImport("user32.dll")] static extern IntPtr DispatchMessageW(ref MSG msg);
	[DllImport("user32.dll")] static extern uint MsgWaitForMultipleObjectsEx(uint count, IntPtr handles, uint ms, uint wake_mask, uint flags);
	[DllImport("user32.dll")] static extern uint SendInput(uint count, INPUT[] inputs, int size);
	[DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr GetModuleHandleW(string name);
	[DllImport("winmm.dll")] static extern uint timeBeginPeriod(uint ms);
	[DllImport("winmm.dll")] static extern uint timeEndPeriod(uint ms);

	public static long[] ticks;
	public static int[] dx;
	public static int[] dy;
	public static long[] device;
	public static int count;
	public static long frequency = Stopwatch.Frequency;

	static wnd_proc_delegate keep_alive;
	const string class_name = "mouse_movement_test_window";

	static IntPtr wnd_proc(IntPtr hwnd, uint msg, IntPtr wparam, IntPtr lparam) {
		return DefWindowProcW(hwnd, msg, wparam, lparam);
	}

	// Self-test only: nudges the pointer left and right so there is something to record.
	static void inject_moves() {
		Thread.Sleep(300);
		INPUT[] one = new INPUT[1];
		for (int i = 0; i < 400; i++) {
			one[0].type = 0;
			one[0].mi.dx = (i % 2 == 0) ? 5 : -5;
			one[0].mi.dy = 0;
			one[0].mi.flags = 0x0001;
			SendInput(1, one, Marshal.SizeOf(typeof(INPUT)));
			Thread.Sleep(1);
		}
	}

	public static void record(int seconds, bool inject) {
		int capacity = seconds * 9000 + 1000;
		ticks = new long[capacity];
		dx = new int[capacity];
		dy = new int[capacity];
		device = new long[capacity];
		count = 0;

		IntPtr instance = GetModuleHandleW(null);
		if (keep_alive == null) {
			keep_alive = new wnd_proc_delegate(wnd_proc);
			WNDCLASS wc = new WNDCLASS();
			wc.wnd_proc = keep_alive;
			wc.instance = instance;
			wc.class_name = class_name;
			RegisterClassW(ref wc);
		}
		IntPtr hwnd = CreateWindowExW(0, class_name, "", 0, 0, 0, 0, 0, new IntPtr(-3), IntPtr.Zero, instance, IntPtr.Zero);
		if (hwnd == IntPtr.Zero) {
			throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
		}

		RAWINPUTDEVICE[] rid = new RAWINPUTDEVICE[1];
		rid[0].usage_page = 1;
		rid[0].usage = 2;
		rid[0].flags = RIDEV_INPUTSINK;
		rid[0].hwnd = hwnd;
		if (!RegisterRawInputDevices(rid, 1, (uint)Marshal.SizeOf(typeof(RAWINPUTDEVICE)))) {
			int err = Marshal.GetLastWin32Error();
			DestroyWindow(hwnd);
			throw new System.ComponentModel.Win32Exception(err);
		}

		ThreadPriority old_priority = Thread.CurrentThread.Priority;
		Thread.CurrentThread.Priority = ThreadPriority.Highest;
		timeBeginPeriod(1);

		Thread injector = null;
		if (inject) {
			injector = new Thread(inject_moves);
			injector.IsBackground = true;
			injector.Start();
		}

		uint raw_size = (uint)Marshal.SizeOf(typeof(RAWINPUT));
		uint header_size = (uint)Marshal.SizeOf(typeof(RAWINPUTHEADER));
		long end = Stopwatch.GetTimestamp() + (long)seconds * Stopwatch.Frequency;
		MSG msg;
		try {
			while (true) {
				long now = Stopwatch.GetTimestamp();
				if (now >= end) {
					break;
				}
				uint wait_ms = (uint)Math.Max(1, (end - now) * 1000 / Stopwatch.Frequency);
				MsgWaitForMultipleObjectsEx(0, IntPtr.Zero, wait_ms, QS_ALLINPUT, MWMO_INPUTAVAILABLE);
				while (PeekMessageW(out msg, IntPtr.Zero, 0, 0, PM_REMOVE)) {
					if (msg.message == WM_INPUT) {
						long t = Stopwatch.GetTimestamp();
						uint size = raw_size;
						RAWINPUT raw;
						uint got = GetRawInputData(msg.lparam, RID_INPUT, out raw, ref size, header_size);
						if (got != 0xFFFFFFFF && raw.header.type == RIM_TYPEMOUSE && (raw.mouse.flags & MOUSE_MOVE_ABSOLUTE) == 0 && count < capacity) {
							ticks[count] = t;
							dx[count] = raw.mouse.last_x;
							dy[count] = raw.mouse.last_y;
							device[count] = raw.header.device.ToInt64();
							count++;
						}
					}
					DispatchMessageW(ref msg);
				}
			}
		} finally {
			timeEndPeriod(1);
			Thread.CurrentThread.Priority = old_priority;
			rid[0].flags = RIDEV_REMOVE;
			rid[0].hwnd = IntPtr.Zero;
			RegisterRawInputDevices(rid, 1, (uint)Marshal.SizeOf(typeof(RAWINPUTDEVICE)));
			DestroyWindow(hwnd);
		}
	}
}
"@
}

function Get-Percentile([double[]]$sorted, [double]$p) {
	if ($sorted.Length -eq 0) { return 0 }
	$i = [int][math]::Floor($p * ($sorted.Length - 1))
	return $sorted[$i]
}

# A report counts as "brisk movement" when it carries at least this many counts.
$min_counts = 4
$standard_periods = @(0.125, 0.25, 0.5, 1.0, 2.0, 4.0, 8.0)

function Measure-Run([bool]$include_injected) {
	$n_all = [mouse_recorder]::count
	$freq = [double][mouse_recorder]::frequency
	$all_ticks = [mouse_recorder]::ticks
	$all_dx = [mouse_recorder]::dx
	$all_dy = [mouse_recorder]::dy
	$all_dev = [mouse_recorder]::device

	# Pick the device that sent the most reports (device 0 = injected, not a real mouse).
	$per_device = @{}
	for ($i = 0; $i -lt $n_all; $i++) {
		$d = $all_dev[$i]
		if ($d -eq 0 -and -not $include_injected) { continue }
		if ($per_device.ContainsKey($d)) { $per_device[$d]++ } else { $per_device[$d] = 1 }
	}
	if ($per_device.Count -eq 0) {
		return $null
	}
	$main = ($per_device.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 1).Key

	$t = New-Object "System.Collections.Generic.List[double]"
	$mag = New-Object "System.Collections.Generic.List[int]"
	$t0 = $all_ticks[0]
	for ($i = 0; $i -lt $n_all; $i++) {
		if ($all_dev[$i] -ne $main) { continue }
		$t.Add(($all_ticks[$i] - $t0) * 1000.0 / $freq)
		$mag.Add([math]::Abs($all_dx[$i]) + [math]::Abs($all_dy[$i]))
	}
	$n = $t.Count
	if ($n -lt 50) {
		return [pscustomobject]@{ reports = $n; too_few = $true; devices = $per_device.Count }
	}

	# Work out the polling period from the typical gap during brisk movement.
	$gaps = New-Object "System.Collections.Generic.List[double]"
	for ($i = 1; $i -lt $n; $i++) {
		$g = $t[$i] - $t[$i - 1]
		if ($g -lt 20 -and $mag[$i] -ge $min_counts -and $mag[$i - 1] -ge $min_counts) { $gaps.Add($g) }
	}
	if ($gaps.Count -lt 50) {
		return [pscustomobject]@{ reports = $n; too_few = $true; devices = $per_device.Count }
	}
	$sorted_gaps = $gaps.ToArray()
	[array]::Sort($sorted_gaps)
	$median_gap = Get-Percentile $sorted_gaps 0.5
	$period = ($standard_periods | Sort-Object { [math]::Abs($_ - $median_gap) } | Select-Object -First 1)

	# Walk through stretches of unbroken brisk movement and compare the number of
	# reports received with the number the clock says should have arrived.
	$expected = 0
	$received = 0
	$fast_ms = 0.0
	$long_gaps = 0
	$longest_gap = 0.0
	$intervals = New-Object "System.Collections.Generic.List[double]"
	$chunk_start = -1
	$chunk_n = 0
	for ($i = 1; $i -lt $n; $i++) {
		$g = $t[$i] - $t[$i - 1]
		$both_fast = ($mag[$i] -ge $min_counts -and $mag[$i - 1] -ge $min_counts)
		if ($both_fast -and $g -le 4.5 * $period) {
			if ($chunk_start -lt 0) { $chunk_start = $i - 1; $chunk_n = 0 }
			$chunk_n++
			$intervals.Add($g)
			if ($chunk_n -ge 250) {
				$d = $t[$i] - $t[$chunk_start]
				$expected += [math]::Round($d / $period)
				$received += $chunk_n
				$fast_ms += $d
				$chunk_start = $i
				$chunk_n = 0
			}
		} else {
			if ($chunk_start -ge 0 -and $chunk_n -gt 0) {
				$d = $t[$i - 1] - $t[$chunk_start]
				$expected += [math]::Round($d / $period)
				$received += $chunk_n
				$fast_ms += $d
			}
			$chunk_start = -1
			$chunk_n = 0
			if ($both_fast -and $g -lt 500) {
				$long_gaps++
				if ($g -gt $longest_gap) { $longest_gap = $g }
			}
		}
	}
	if ($chunk_start -ge 0 -and $chunk_n -gt 0) {
		$d = $t[$n - 1] - $t[$chunk_start]
		$expected += [math]::Round($d / $period)
		$received += $chunk_n
		$fast_ms += $d
	}

	$sorted = $intervals.ToArray()
	[array]::Sort($sorted)
	$on_time = 0
	foreach ($g in $sorted) {
		if ($g -ge 0.75 * $period -and $g -le 1.25 * $period) { $on_time++ }
	}
	$missing = [math]::Max(0, $expected - $received)

	return [pscustomobject]@{
		too_few = $false
		devices = $per_device.Count
		reports = $n
		period_ms = $period
		fast_seconds = [math]::Round($fast_ms / 1000, 1)
		rate_hz = if ($fast_ms -gt 0) { [math]::Round($received * 1000 / $fast_ms, 1) } else { 0 }
		expected = [int]$expected
		missing = [int]$missing
		missing_pct = if ($expected -gt 0) { [math]::Round(100.0 * $missing / $expected, 3) } else { 0 }
		on_time_pct = if ($sorted.Length -gt 0) { [math]::Round(100.0 * $on_time / $sorted.Length, 1) } else { 0 }
		p99_ms = [math]::Round((Get-Percentile $sorted 0.99), 2)
		max_ms = if ($sorted.Length -gt 0) { [math]::Round($sorted[$sorted.Length - 1], 2) } else { 0 }
		long_gaps = $long_gaps
		longest_gap_ms = [math]::Round($longest_gap, 1)
		t = $t
	}
}

# ---------------------------------------------------------------------------

if (-not $no_prompt) {
	Write-Host ""
	Write-Host "Mouse movement test" -ForegroundColor Cyan
	Write-Host "-------------------"
	if ($label -eq "") {
		$label = Read-Host "Name for this run (for example: new cable, old cable)"
	}
	Write-Host ""
	Write-Host "When you hear the beep, move the mouse in brisk circles, about the size"
	Write-Host "of a saucer, and keep going without stopping until the second beep"
	Write-Host "($seconds seconds). Don't click."
	Write-Host ""
	foreach ($c in 5..1) {
		Write-Host "  starting in $c ..."
		Start-Sleep -Seconds 1
	}
	[console]::Beep(880, 250)
	Write-Host "  GO - keep circling" -ForegroundColor Green
}
if ($label -eq "") { $label = "unnamed" }

[mouse_recorder]::record($seconds, [bool]$self_test)

if (-not $no_prompt) {
	[console]::Beep(660, 400)
	Write-Host "  Done. Working out the result ..."
	Write-Host ""
}

$r = Measure-Run ([bool]$self_test)

if ($null -eq $r) {
	Write-Host "No mouse reports were received at all. Was the mouse moving?" -ForegroundColor Yellow
} elseif ($r.too_few) {
	Write-Host "Only $($r.reports) usable reports were received - not enough to measure. Move the mouse briskly for the whole run." -ForegroundColor Yellow
} else {
	Write-Host ("Run:                      {0}" -f $label)
	Write-Host ("Reports received:         {0}" -f $r.reports)
	Write-Host ("Polling period:           {0} ms" -f $r.period_ms)
	Write-Host ("Brisk movement measured:  {0} of {1} seconds" -f $r.fast_seconds, $seconds)
	Write-Host ("Report rate while moving: {0} per second" -f $r.rate_hz)
	Write-Host ("Reports missing:          {0} of {1} expected ({2}%)" -f $r.missing, $r.expected, $r.missing_pct) -ForegroundColor White
	Write-Host ("Arrived on time:          {0}%  (within a quarter of a period)" -f $r.on_time_pct)
	Write-Host ("Slowest 1% of gaps:       {0} ms or more; longest {1} ms" -f $r.p99_ms, $r.max_ms)
	Write-Host ("Longer stalls mid-motion: {0}{1}" -f $r.long_gaps, $(if ($r.long_gaps -gt 0) { " (longest $($r.longest_gap_ms) ms)" } else { "" }))
	if ($r.devices -gt 1) {
		Write-Host "Note: more than one mouse sent reports; only the busiest was measured." -ForegroundColor Yellow
	}
	if ($r.fast_seconds -lt 0.5 * $seconds) {
		Write-Host "Note: the mouse was moving briskly for less than half the run. Repeat it for a better measurement." -ForegroundColor Yellow
	}

	if (-not $self_test) {
		$results_dir = Join-Path $PSScriptRoot "results"
		if (-not (Test-Path $results_dir)) { [void](New-Item -ItemType Directory -Path $results_dir) }
		$stamp = Get-Date -Format "yyyyMMdd_HHmmss"
		$safe_label = ($label -replace "[^A-Za-z0-9 _-]", "").Trim() -replace "\s+", "_"
		if ($safe_label -eq "") { $safe_label = "unnamed" }

		# Raw arrival times in milliseconds, one per line, for later analysis.
		$sb = New-Object System.Text.StringBuilder
		[void]$sb.AppendLine("t_ms")
		foreach ($v in $r.t) { [void]$sb.AppendLine($v.ToString("F4", [Globalization.CultureInfo]::InvariantCulture)) }
		[IO.File]::WriteAllText((Join-Path $results_dir "${stamp}_${safe_label}.csv"), $sb.ToString())

		[pscustomobject]@{
			when = (Get-Date -Format "yyyy-MM-dd HH:mm:ss")
			label = $label
			seconds = $seconds
			reports = $r.reports
			period_ms = $r.period_ms
			fast_seconds = $r.fast_seconds
			rate_hz = $r.rate_hz
			expected = $r.expected
			missing = $r.missing
			missing_pct = $r.missing_pct
			on_time_pct = $r.on_time_pct
			p99_ms = $r.p99_ms
			max_ms = $r.max_ms
			long_gaps = $r.long_gaps
			longest_gap_ms = $r.longest_gap_ms
		} | Export-Csv -Path (Join-Path $results_dir "summary.csv") -Append -NoTypeInformation

		Write-Host ""
		Write-Host "All runs so far:" -ForegroundColor Cyan
		Import-Csv (Join-Path $results_dir "summary.csv") |
			Format-Table -AutoSize when, label, fast_seconds, rate_hz, missing, missing_pct, on_time_pct, p99_ms, long_gaps |
			Out-String | Write-Host
		Write-Host "The figure to compare between cables is missing_pct (lower is better)."
	}
}

if (-not $no_prompt) {
	Write-Host ""
	[void](Read-Host "Press Enter to close")
}
