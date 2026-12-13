'use strict';

const fs = require('node:fs/promises');
const path = require('node:path');
const { createHash } = require('node:crypto');
const { createReadStream } = require('node:fs');
const { spawnSync } = require('node:child_process');
const { version } = require('./package.json');

const root = path.resolve(__dirname, '..');
const output = path.join(root, 'dist', 'windows');
const build = path.join(root, 'build', 'windows');
const downloads = path.join(build, 'downloads');
const onWindows = process.platform === 'win32';
const electronVersion = 'v45.6.1';
const electronZip = `electron-${electronVersion}-win32-x64.zip`;
const witFolder = 'wit-v3.05a-r8638-cygwin64';
const archiveName = `Wii-WBFS-Windows-x64-${version}.zip`;

function run(command, args, options = {}) {
  const result = spawnSync(command, args, { stdio: 'inherit', ...options });
  if (result.error) throw result.error;
  if (result.status !== 0) throw new Error(`${command} завершился с кодом ${result.status}.`);
}

async function sha256(file) {
  const hash = createHash('sha256');
  for await (const chunk of createReadStream(file)) hash.update(chunk);
  return hash.digest('hex');
}

async function fetch(name, digest, url, stage) {
  const cached = path.join(downloads, name);
  if (await sha256(cached).catch(() => '') === digest) return cached;
  const file = path.join(stage, name);
  run(onWindows ? 'curl.exe' : 'curl', ['--fail', '--location', '--silent', '--show-error', '--retry', '2', url, '--output', file]);
  if (await sha256(file) !== digest) throw new Error(`Контрольная сумма не совпала для ${name}.`);
  await fs.copyFile(file, cached);
  return cached;
}

async function copyFiles(from, to, entries) {
  await fs.mkdir(to, { recursive: true });
  for (const entry of entries) await fs.copyFile(path.join(from, entry), path.join(to, entry));
}

async function unpackWit(tar, stage) {
  const filename = witFolder + '.zip';
  let archive;
  try {
    archive = await fetch(filename, '049670558970f0cea2796d68e0ba1e48491474b5708bf12a95ab8a185f4e59c1',
      'https://wit.wiimm.de/download/' + filename, stage);
  } catch (error) {
    console.warn('Использую проверенную копию WIT из выпуска Windows 1.10.3.', error.message);
    const backup = await fetch('Wii-WBFS-Windows-x64-1.10.3.zip',
      '3427e8087ceb0232391fcc4e6564ab9ccfe8987ccc314af3c92e57960ea092f9',
      'https://github.com/MiChiRose/wii-wbfs/releases/download/windows-v1.10.3/Wii-WBFS-Windows-x64-1.10.3.zip', stage);
    const previous = await fs.mkdtemp(path.join(stage, 'previous-'));
    const license = 'Wiimms ISO Tools GPL-2.0.txt';
    const source = 'Wiimms ISO Tools source.txt';
    run(tar, ['-xf', backup, '-C', previous, 'Wii WBFS/resources/wit', 'Wii WBFS/Notices/' + license, 'Wii WBFS/Notices/' + source]);
    const extracted = path.join(previous, 'Wii WBFS');
    const root = path.join(stage, witFolder);
    await fs.mkdir(path.join(root, 'doc'), { recursive: true });
    await fs.rename(path.join(extracted, 'resources', 'wit'), path.join(root, 'bin'));
    await fs.rename(path.join(extracted, 'Notices', license), path.join(root, 'gpl-2.0.txt'));
    await fs.rename(path.join(extracted, 'Notices', source), path.join(root, 'doc', 'wit-source.txt'));
    return;
  }
  run(tar, ['-xf', archive, '-C', stage]);
}

function installBuildDependencies(folder) {
  const args = ['ci', '--prefix', folder, '--ignore-scripts', '--no-audit', '--no-fund', '--registry', 'https://registry.npmjs.org'];
  if (onWindows) {
    const npm = path.join(path.dirname(process.execPath), 'node_modules', 'npm', 'bin', 'npm-cli.js');
    run(process.execPath, [npm, ...args]);
  } else {
    run('npm', args);
  }
}

async function buildRelease() {
  await fs.mkdir(downloads, { recursive: true });
  await fs.mkdir(output, { recursive: true });
  const stage = await fs.mkdtemp(path.join(build, 'package-'));
  const tar = onWindows ? 'tar.exe' : 'tar';
  try {
    const engineSource = await fetch('x-channel-manager.tar.gz',
      'a4819b08ef0e03983860379b4b67980541947ae1a95ef7f5dc805a8de9a56649',
      'https://codeload.github.com/Hackerman696/x-channel-manager-wii/tar.gz/405d74457684bac8194179b2c88f6eeb6a1ced78', stage);
    const banner = await fetch('usbloadergx-uneo.wad',
      '17fed08e433b4baccf020fbf73aa28c8b7a21426d82f909ecb1281410521b3cb',
      'https://raw.githubusercontent.com/wiidev/usbloadergx/0eb2244f711e6ab5eab78518ba236306c362c753/USBLoaderGX_forwarder%5BUNEO%5D.wad', stage);
    const nod = await fetch('nodtool-windows-x86_64.exe', 'f65de62c44f0ad5d179eff85bd1e92099713ffacbf717f651fb761129a25c7bc',
      'https://github.com/encounter/nod/releases/download/v2.0.0-alpha.12/nodtool-windows-x86_64.exe', stage);
    const nodSource = await fetch('nod-v2.0.0-alpha.12.tar.gz', 'e696c90d37cbf9f1daf9edafca021c2a4006a9b9d7261af6f573f602522aa5cc',
      'https://codeload.github.com/encounter/nod/tar.gz/refs/tags/v2.0.0-alpha.12', stage);
    const gxArchive = await fetch('wiigsc-1.1.zip',
      '1da88f26ae48afad0815c4399190d92a2941d44cada3566dd026749d76672e82',
      'https://github.com/modmii/WiiGSC/releases/download/1.1/WiiGSC.zip', stage);
    const electron = await fetch(electronZip,
      'e7677a96d51a3c6f4eb6b3d9fc68600f50720e31b9d9ce2f5afab1bbe091348d',
      `https://github.com/electron/electron/releases/download/${electronVersion}/${electronZip}`, stage);

    const channels = path.join(root, 'build', 'vendor', 'x-channel-manager-wii-main');
    const vendor = path.join(stage, 'node');
    const app = path.join(stage, 'Wii WBFS');
    for (const folder of [channels, vendor, app]) await fs.mkdir(folder, { recursive: true });
    run(tar, ['-xf', engineSource, '-C', channels, '--strip-components', '1']);
    run('git', ['-c', 'core.autocrlf=false', 'apply', '--unidiff-zero', '-p0', '--directory=build/vendor/x-channel-manager-wii-main/src/lib/wad',
      'scripts/wiigsc-usb.patch'], { cwd: root });
    run(tar, ['-xf', gxArchive, '-C', stage, 'Loaders/USBLoaderGXForwarder.dol', 'Loaders/CFGUSBForwarder.dol']);
    await unpackWit(tar, stage);
    run(tar, ['-xf', electron, '-C', app]);
    await fs.rename(path.join(app, 'electron.exe'), path.join(app, 'Wii WBFS.exe'));

    await copyFiles(path.join(root, 'scripts'), vendor, ['package.json', 'package-lock.json']);
    installBuildDependencies(vendor);

    const resources = path.join(app, 'resources');
    const frontend = path.join(resources, 'app');
    const tools = path.join(resources, 'wit');
    const tiles = path.join(resources, 'Wii Tiles');
    const notices = path.join(app, 'Notices');
    await copyFiles(__dirname, frontend, ['main.cjs', 'cards.cjs', 'card-ui.js', 'index.html', 'preload.cjs', 'renderer.js', 'ui.css',
      'images.cjs', 'library.cjs', 'tiles.cjs', 'gamecube-banner.cjs', 'saves.cjs', 'package.json', 'icon.png']);
    await copyFiles(path.join(root, 'Assets', 'Consoles'), path.join(frontend, 'media'), ['wii.png', 'gameCube.png', 'wiiU.png']);
    await fs.cp(path.join(root,'desk'), path.join(frontend,'desk'), { recursive:true, filter: file => !file.endsWith('.test.cjs') });
    const witRoot = path.join(stage, witFolder);
    await copyFiles(path.join(witRoot, 'bin'), tools, ['wit.exe', 'cygwin1.dll', 'cygcrypto-1.1.dll', 'cygncursesw-10.dll', 'cygz.dll']);
    await copyFiles(path.join(channels, 'assets', 'wiigsc-v1.1'), tiles, ['universal-base.wxd', 'USBLoaderGXForwarderSD.dol']);
    const cfgDol = path.join(stage, 'Loaders', 'CFGUSBForwarder.dol');
    if (await sha256(cfgDol) !== '7080f8e904c597cb63f647bacfb86a9545b2b131e42b2712a9304a0f6b0a422e') throw new Error('Некорректный CFG forwarder.');
    await fs.copyFile(cfgDol, path.join(tiles, 'CFGUSBForwarder.dol'));
    const usbDol = path.join(stage, 'Loaders', 'USBLoaderGXForwarder.dol');
    if (await sha256(usbDol) !== 'ff31340547ddf9eaad6ccc10491333fe59770d0fe978fc233e504c0399d7d671') throw new Error('Некорректный USB forwarder.');
    await fs.copyFile(usbDol, path.join(tiles, 'USBLoaderGXForwarder.dol'));
    await fs.copyFile(nod, path.join(tools, 'nodtool.exe'));
    await fs.mkdir(path.join(notices, 'nodtool'), { recursive: true });
    run(tar, ['-xf', nodSource, '-C', path.join(notices, 'nodtool'), '--strip-components', '1',
      'nod-2.0.0-alpha.12/LICENSE-MIT', 'nod-2.0.0-alpha.12/LICENSE-APACHE']);
    await fs.copyFile(banner, path.join(tiles, 'loader-banner.wad'));
    await copyFiles(root, notices, ['LICENSE', 'THIRD_PARTY_NOTICES.md']);
    await fs.copyFile(path.join(witRoot, 'gpl-2.0.txt'), path.join(notices, 'Wiimms ISO Tools GPL-2.0.txt'));
    await fs.copyFile(path.join(witRoot, 'doc', 'wit-source.txt'), path.join(notices, 'Wiimms ISO Tools source.txt'));
    await fs.copyFile(path.join(channels, 'THIRD_PARTY_NOTICES.md'), path.join(notices, 'X-Channel Manager notices.md'));
    await fs.copyFile(engineSource, path.join(notices, 'X-Channel Manager source.tar.gz'));
    await fs.copyFile(path.join(vendor, 'node_modules', 'aes-js', 'LICENSE.txt'), path.join(notices, 'aes-js license.txt'));

    const esbuild = path.join(vendor, 'node_modules', 'esbuild', 'bin', 'esbuild');
    run(process.execPath, [esbuild, path.join(root, 'TileEngine.ts'), '--bundle', '--platform=browser',
      '--format=iife', '--target=safari16', '--minify', '--legal-comments=eof', `--outfile=${path.join(tiles, 'tile-engine.js')}`],
    { env: { ...process.env, NODE_PATH: path.join(vendor, 'node_modules') } });

    if (onWindows) {
      run(process.execPath, ['--test', path.join(__dirname, 'library.test.cjs'), path.join(root, 'desk', 'manager.test.cjs'), path.join(root, 'desk', 'card.test.cjs')], {
        env: { ...process.env, WII_WBFS_TEST_WIT: path.join(tools, 'wit.exe'), WII_WBFS_TEST_NOD: path.join(tools, 'nodtool.exe') }
      });
      const tests = path.join(__dirname, 'tests');
      installBuildDependencies(tests);
      run(process.execPath, [path.join(tests, 'smoke.cjs'), app, stage]);
    }

    const archive = path.join(stage, archiveName);
    run(tar, ['-a', '-cf', archive, '-C', stage, 'Wii WBFS']);
    await fs.copyFile(archive, path.join(output, archiveName));
    await fs.writeFile(path.join(output, 'SHA256SUMS.txt'), `${await sha256(archive)}  ${archiveName}\n`);
    console.log(path.join(output, archiveName));
  } finally {
    await fs.rm(stage, { recursive: true, force: true });
  }
}

buildRelease().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
