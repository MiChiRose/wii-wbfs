'use strict';
const path = require('node:path');
const { promisify } = require('node:util');
const execFile = promisify(require('node:child_process').execFile);
async function discover() {
  if (process.platform !== 'win32') return [];
  const command = [
    '[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)',
    '$external=@(Get-Disk -ErrorAction SilentlyContinue | Where-Object {$_.BusType -in @("SD","MMC","USB")} | Get-Partition -ErrorAction SilentlyContinue | Where-Object DriveLetter | ForEach-Object {([string]$_.DriveLetter)+":"})',
    '$cards=@(Get-CimInstance Win32_LogicalDisk | Where-Object {($_.DriveType -eq 2 -or $_.DeviceID -in $external) -and $_.VolumeSerialNumber} | Select-Object DeviceID,VolumeName,VolumeSerialNumber)',
    'ConvertTo-Json -InputObject $cards -Compress',
  ].join(';');
  const shell = path.join(
    process.env.SystemRoot,
    'System32',
    'WindowsPowerShell',
    'v1.0',
    'powershell.exe',
  );
  const { stdout } = await execFile(shell, ['-NoProfile', '-NonInteractive', '-Command', command], {
    windowsHide: true,
    timeout: 12000,
  });
  const cards = [];
  for (const d of JSON.parse(stdout)) {
    if (!/^[A-Z]:$/i.test(d.DeviceID)) continue;
    const root = d.DeviceID + '\\';
    cards.push({
      root,
      id: d.DeviceID + '-' + d.VolumeSerialNumber,
      name: (d.VolumeName || 'Накопитель') + ' (' + d.DeviceID + ')',
    });
  }
  return cards;
}
module.exports = { discover };
