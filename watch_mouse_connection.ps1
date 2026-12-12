# Watch mouse connection
#
# Shows how the Razer mouse is currently connected (high speed or the slower
# full-speed fallback) and prints a new line every time that changes, so you
# can unplug and replug and see the result straight away. Each change is also
# written to results\connection_log.csv.
#
# It only reads. It changes nothing on the PC.
param(
	[switch]$once
)

$ErrorActionPreference = "Stop"

if (-not ("usb_walk" -as [type])) {
	Add-Type -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;

public static class usb_walk {
	[DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
	static extern SafeFileHandle CreateFile(string name, uint access, uint share, IntPtr sec, uint disp, uint flags, IntPtr tmpl);

	[DllImport("kernel32.dll", SetLastError = true)]
	static extern bool DeviceIoControl(SafeFileHandle h, uint code, byte[] in_buf, int in_size, byte[] out_buf, int out_size, out int returned, IntPtr ov);

	const uint IOCTL_CONNECTION_INFO_EX = 0x220448;
	const uint IOCTL_CONNECTION_NAME = 0x220414;

	static string hub_name(SafeFileHandle h, int port) {
		byte[] buf = new byte[8 + 1024];
		BitConverter.GetBytes(port).CopyTo(buf, 0);
		int returned;
		if (!DeviceIoControl(h, IOCTL_CONNECTION_NAME, buf, buf.Length, buf, buf.Length, out returned, IntPtr.Zero)) {
			return null;
		}
		string s = Encoding.Unicode.GetString(buf, 8, buf.Length - 8);
		int end = s.IndexOf('\0');
		if (end >= 0) {
			s = s.Substring(0, end);
		}
		return s.Length > 0 ? s : null;
	}

	static void walk(string path, string chain, int vid, List<string> found, int depth) {
		SafeFileHandle h = CreateFile(path, 0x40000000, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);
		if (h.IsInvalid) {
			return;
		}
		try {
			for (int port = 1; port <= 32; port++) {
				byte[] buf = new byte[35 + 11 * 30];
				BitConverter.GetBytes(port).CopyTo(buf, 0);
				int returned;
				if (!DeviceIoControl(h, IOCTL_CONNECTION_INFO_EX, buf, buf.Length, buf, buf.Length, out returned, IntPtr.Zero)) {
					break;
				}
				if (BitConverter.ToInt32(buf, 31) != 1) {
					continue;
				}
				int v = BitConverter.ToUInt16(buf, 12);
				int p = BitConverter.ToUInt16(buf, 14);
				int speed = buf[23];
				bool is_hub = buf[24] != 0;
				string id = v.ToString("X4") + ":" + p.ToString("X4");
				if (is_hub) {
					string name = hub_name(h, port);
					if (name != null && depth < 6) {
						walk("\\\\.\\" + name, chain.Length > 0 ? chain + " > " + id : id, vid, found, depth + 1);
					}
				} else if (v == vid) {
					found.Add(id + "|" + speed + "|" + chain);
				}
			}
		} finally {
			h.Close();
		}
	}

	// Returns one "VID:PID|speed|hub chain" entry per matching device.
	public static string[] find(string[] root_paths, int vid) {
		List<string> found = new List<string>();
		foreach (string root in root_paths) {
			walk(root, "", vid, found, 0);
		}
		return found.ToArray();
	}
}
"@
}

$razer_vid = 0x1532
$high_speed_mouse = "1532:00B2"
$hub_names = @{ "05E3:0608" = "the active cable" }
$speed_names = @("low speed", "full speed", "HIGH SPEED", "SuperSpeed")

$roots = @(Get-PnpDevice -PresentOnly |
	Where-Object { $_.InstanceId -like "USB\ROOT_HUB*" } |
	ForEach-Object { "\\?\" + ($_.InstanceId -replace "\\", "#") + "#{f18a0e88-c30c-11d0-8815-00a0c906bed8}" })

$results_dir = Join-Path $PSScriptRoot "results"
$log_file = Join-Path $results_dir "connection_log.csv"

function Get-State {
	$found = [usb_walk]::find([string[]]$roots, $razer_vid)
	if ($found.Count -eq 0) {
		return [pscustomobject]@{ key = "none"; text = "mouse not connected"; good = $null }
	}
	$parts = $found[0] -split "\|"
	$id = $parts[0]
	$speed = [int]$parts[1]
	$chain = $parts[2]
	if ($chain -eq "") {
		$via = "plugged straight into a PC port (or through a plain extension)"
	} else {
		$last_hub = ($chain -split " > ")[-1]
		$via = "through " + $(if ($hub_names.ContainsKey($last_hub)) { $hub_names[$last_hub] } else { "hub $last_hub" })
	}
	if ($id -eq $high_speed_mouse) {
		if ($speed -eq 2) {
			$text = "HIGH SPEED - good, 1000 reports a second - $via"
			$good = $true
		} else {
			$text = "$($speed_names[$speed]) FALLBACK - only 125 reports a second - $via. Unplug the mouse and plug it back in."
			$good = $false
		}
	} else {
		$text = "mouse $id at $($speed_names[$speed]) - $via"
		$good = $null
	}
	return [pscustomobject]@{ key = $found[0]; text = $text; good = $good }
}

if (-not $once) {
	Write-Host ""
	Write-Host "Watching the mouse connection. Leave this window open; close it to stop." -ForegroundColor Cyan
	Write-Host "One high beep = high speed. Two low beeps = fallback."
	Write-Host ""
}

$last_key = $null
while ($true) {
	$s = Get-State
	if ($s.key -ne $last_key) {
		$now = Get-Date
		$colour = if ($s.good -eq $true) { "Green" } elseif ($s.good -eq $false) { "Yellow" } else { "Gray" }
		Write-Host ("{0}  {1}" -f $now.ToString("HH:mm:ss"), $s.text) -ForegroundColor $colour
		if (-not $once) {
			if (-not (Test-Path $results_dir)) { [void](New-Item -ItemType Directory -Path $results_dir) }
			[pscustomobject]@{ when = $now.ToString("yyyy-MM-dd HH:mm:ss"); state = $s.text } |
				Export-Csv -Path $log_file -Append -NoTypeInformation
			if ($s.good -eq $true) {
				[console]::Beep(1200, 200)
			} elseif ($s.good -eq $false) {
				[console]::Beep(400, 200)
				[console]::Beep(400, 200)
			}
		}
		$last_key = $s.key
	}
	if ($once) { break }
	Start-Sleep -Milliseconds 500
}
