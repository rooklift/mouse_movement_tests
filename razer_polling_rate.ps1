# Razer DeathAdder V3 polling rate
#
# Reads or sets the polling-rate setting stored in a wired Razer DeathAdder V3
# (USB ID 1532:00B2) by sending it the same vendor command Razer's own software
# uses. Nothing is installed and no admin rights are needed.
#
# Why this exists: when this mouse comes up in its full-speed fallback (see the
# watcher), it delivers one eighth of its configured rate - 125 reports a
# second when set to 1000. Setting it to 8000 while in fallback should
# therefore give 1000 reports a second without unplugging anything.
#
# Usage:
#   razer_polling_rate.ps1                  dry run: shows what would be sent, sends nothing
#   razer_polling_rate.ps1 -query           asks the mouse for its current setting
#   razer_polling_rate.ps1 -set_rate 8000   changes the setting (125, 500, 1000, 2000, 4000 or 8000)
#
# The command format comes from the OpenRazer project's documentation of the
# protocol (https://github.com/openrazer/openrazer): feature report of 90
# bytes, command class 0x00, command 0x40 to set and 0xC0 to get, transaction
# id 0x1F for this model.
param(
	[switch]$query,
	[int]$set_rate = 0
)

$ErrorActionPreference = "Stop"

$mouse_id = "VID_1532&PID_00B2"
$rates = @(8000, 4000, 2000, 1000, 500, 125)
$rate_codes = @{ 8000 = 0x01; 4000 = 0x02; 2000 = 0x04; 1000 = 0x08; 500 = 0x10; 125 = 0x40 }
$transaction_id = 0x1F
$report_length = 90

if ($set_rate -ne 0 -and $rates -notcontains $set_rate) {
	Write-Host "Unsupported rate $set_rate. Use one of: $($rates -join ', ')." -ForegroundColor Yellow
	exit 1
}

# >>> csharp
if (-not ("razer_hid" -as [type])) {
	Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

public static class razer_hid {
	[DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
	static extern SafeFileHandle CreateFile(string name, uint access, uint share, IntPtr sec, uint disp, uint flags, IntPtr tmpl);

	[DllImport("hid.dll", SetLastError = true)]
	static extern bool HidD_GetPreparsedData(SafeFileHandle h, out IntPtr preparsed);

	[DllImport("hid.dll")]
	static extern bool HidD_FreePreparsedData(IntPtr preparsed);

	[DllImport("hid.dll")]
	static extern int HidP_GetCaps(IntPtr preparsed, byte[] caps);

	[DllImport("hid.dll", SetLastError = true)]
	static extern bool HidD_SetFeature(SafeFileHandle h, byte[] buffer, int length);

	[DllImport("hid.dll", SetLastError = true)]
	static extern bool HidD_GetFeature(SafeFileHandle h, byte[] buffer, int length);

	static SafeFileHandle open(string path) {
		// Access 0: enough for feature reports, and works on a mouse Windows already has open.
		SafeFileHandle h = CreateFile(path, 0, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);
		if (h.IsInvalid) {
			throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
		}
		return h;
	}

	// Returns { usage page, usage, feature report byte length } or null if it cannot be read.
	public static int[] capabilities(string path) {
		SafeFileHandle h;
		try {
			h = open(path);
		} catch {
			return null;
		}
		try {
			IntPtr preparsed;
			if (!HidD_GetPreparsedData(h, out preparsed)) {
				return null;
			}
			try {
				byte[] caps = new byte[64];
				if (HidP_GetCaps(preparsed, caps) != 0x00110000) {
					return null;
				}
				return new int[] { BitConverter.ToUInt16(caps, 2), BitConverter.ToUInt16(caps, 0), BitConverter.ToUInt16(caps, 8) };
			} finally {
				HidD_FreePreparsedData(preparsed);
			}
		} finally {
			h.Close();
		}
	}

	// Sends one feature report and reads the reply. Both buffers start with the report id byte (0).
	public static byte[] exchange(string path, byte[] request) {
		SafeFileHandle h = open(path);
		try {
			if (!HidD_SetFeature(h, request, request.Length)) {
				throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
			}
			byte[] reply = new byte[request.Length];
			for (int attempt = 0; attempt < 6; attempt++) {
				System.Threading.Thread.Sleep(25);
				Array.Clear(reply, 0, reply.Length);
				if (!HidD_GetFeature(h, reply, reply.Length)) {
					throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
				}
				// Status 1 means "busy": ask again.
				if (reply[1] != 0x01) {
					break;
				}
			}
			return reply;
		} finally {
			h.Close();
		}
	}
}
"@
}
# <<< csharp

# Builds a request. Index 0 is the HID report id; the 90-byte Razer report follows.
function New-Report([int]$command_id, [byte[]]$arguments) {
	$b = New-Object byte[] ($report_length + 1)
	$b[2] = $transaction_id
	$b[6] = $arguments.Length
	$b[7] = 0x00
	$b[8] = $command_id
	for ($i = 0; $i -lt $arguments.Length; $i++) { $b[9 + $i] = $arguments[$i] }
	$crc = 0
	for ($i = 3; $i -le 88; $i++) { $crc = $crc -bxor $b[$i] }
	$b[89] = $crc
	return ,$b
}

function Format-Bytes([byte[]]$b, [int]$count = 12) {
	return (($b | Select-Object -First $count | ForEach-Object { $_.ToString("X2") }) -join " ") + " ..."
}

$status_names = @{ 0 = "new"; 1 = "busy"; 2 = "ok"; 3 = "failed"; 4 = "timed out"; 5 = "not supported" }

# Find the mouse's HID interface that accepts the 90-byte feature report.
$candidates = @(Get-PnpDevice -PresentOnly |
	Where-Object { $_.InstanceId -like "HID\$mouse_id*" } |
	ForEach-Object {
		$path = "\\?\" + ($_.InstanceId -replace "\\", "#") + "#{4d1e55b2-f16f-11cf-88cb-001111000030}"
		$caps = [razer_hid]::capabilities($path)
		[pscustomobject]@{
			instance = $_.InstanceId
			path = $path
			usage = if ($caps) { "{0:X4}:{1:X4}" -f $caps[0], $caps[1] } else { "unreadable" }
			feature_length = if ($caps) { $caps[2] } else { 0 }
		}
	})

if ($candidates.Count -eq 0) {
	Write-Host "No DeathAdder V3 (1532:00B2) is connected." -ForegroundColor Yellow
	exit 1
}

Write-Host "HID interfaces of the mouse:"
$candidates | ForEach-Object { Write-Host ("  {0}  usage {1}  feature report {2} bytes" -f $_.instance, $_.usage, $_.feature_length) }

$target = $candidates |
	Where-Object { $_.feature_length -eq ($report_length + 1) } |
	Sort-Object { if ($_.instance -match "MI_00") { 0 } else { 1 } } |
	Select-Object -First 1
if ($null -eq $target) {
	Write-Host "None of them accepts a $report_length-byte feature report, so nothing can be sent." -ForegroundColor Yellow
	exit 1
}
Write-Host "Using: $($target.instance)"
Write-Host ""

function Get-Rate {
	$reply = [razer_hid]::exchange($target.path, (New-Report 0xC0 ([byte[]]@(0x00))))
	$status = [int]$reply[1]
	if ($status -ne 2) {
		Write-Host "Query reply status: $status ($($status_names[$status])). Reply: $(Format-Bytes $reply)" -ForegroundColor Yellow
		return $null
	}
	$code = [int]$reply[10]
	$rate = $rates | Where-Object { $rate_codes[$_] -eq $code } | Select-Object -First 1
	if ($null -eq $rate) {
		Write-Host "Mouse returned an unknown rate code 0x$($code.ToString('X2')). Reply: $(Format-Bytes $reply)" -ForegroundColor Yellow
		return $null
	}
	return $rate
}

if (-not $query -and $set_rate -eq 0) {
	Write-Host "Dry run - nothing has been sent to the mouse." -ForegroundColor Cyan
	Write-Host "A query would send:        $(Format-Bytes (New-Report 0xC0 ([byte[]]@(0x00))))"
	foreach ($r in $rates) {
		Write-Host ("Setting {0,4} would send:   {1}" -f $r, (Format-Bytes (New-Report 0x40 ([byte[]]@(0x00, $rate_codes[$r])))))
	}
	Write-Host ""
	Write-Host "Run with -query to read the current setting, or -set_rate <rate> to change it."
	exit 0
}

$before = Get-Rate
if ($null -ne $before) { Write-Host "Current setting: $before Hz" }

if ($set_rate -ne 0) {
	$code = [byte]$rate_codes[$set_rate]
	# Razer's software sends the setting twice, once with a leading 0 and once with a leading 1.
	foreach ($first in 0x00, 0x01) {
		$reply = [razer_hid]::exchange($target.path, (New-Report 0x40 ([byte[]]@($first, $code))))
		$status = [int]$reply[1]
		Write-Host ("Set {0} Hz (part {1} of 2): {2}" -f $set_rate, ($first + 1), $status_names[$status])
		if ($status -ne 2 -and $status -ne 1) {
			Write-Host "The mouse did not accept the command. Reply: $(Format-Bytes $reply)" -ForegroundColor Yellow
			exit 1
		}
	}
	Start-Sleep -Milliseconds 300
	$after = Get-Rate
	if ($null -ne $after) {
		Write-Host "Setting now reads: $after Hz" -ForegroundColor $(if ($after -eq $set_rate) { "Green" } else { "Yellow" })
	}
}
