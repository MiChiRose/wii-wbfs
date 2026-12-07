'use strict';
const fs = require('node:fs/promises');
const path = require('node:path');
const { promisify } = require('node:util');
const execFile = promisify(require('node:child_process').execFile);
async function discover() {
  if (process.platform !== 'win32') return [];
  const command = [
    '[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)',
    '$sd=@(Get-Disk -ErrorAction SilentlyContinue | Where-Object {$_.BusType -in @("SD","MMC")} | Get-Partition -ErrorAction SilentlyContinue | Where-Object DriveLetter | ForEach-Object {([string]$_.DriveLetter)+":"})',
    '$cards=@(Get-CimInstance Win32_LogicalDisk | Where-Object {($_.DriveType -eq 2 -or $_.DeviceID -in $sd) -and $_.VolumeSerialNumber} | Select-Object DeviceID,VolumeName,VolumeSerialNumber,@{Name="SD";Expression={$_.DeviceID -in $sd}})',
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
    let matches = d.SD || /(?:^|[^a-z])(?:micro)?sd(?:hc|xc)?(?:$|[^a-z])/i.test(d.VolumeName || '');
    for (const folder of ['wbfs', 'games', 'apps/nintendont', 'apps/usbloader_gx']) {
      if (matches) break;
      matches = (await fs.lstat(path.join(root, folder)).catch(() => null))?.isDirectory();
    }
    if (matches)
      cards.push({
        root,
        id: d.DeviceID + '-' + d.VolumeSerialNumber,
        name: (d.VolumeName || 'Карта') + ' (' + d.DeviceID + ')',
      });
  }
  return cards;
}
module.exports = { discover };
