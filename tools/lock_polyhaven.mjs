#!/usr/bin/env node
/** Add Poly Haven downloads, SHA-256 pins and attribution to the repository. */
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { parseArgs } from 'node:util';
import { sanitizeJpegProcessingHistory } from './asset_metadata.mjs';
import { request, resolveFile, safePath, sha256, validateManifest, validateUrl } from './sync_assets.mjs';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const API = 'https://api.polyhaven.com';
const PREFIX = 'game/assets/polyhaven';
const USAGE = 'node tools/lock_polyhaven.mjs add --kind textures|models|hdris --res 1k|2k|4k [--purpose TEXT] [--dry-run] ASSET_ID ...';
const RESERVED = /^(?:con|prn|aux|nul|com[1-9]|lpt[1-9])(?:\.|$)/i;

function checkVariant(kind, res, id) {
  if (!['textures', 'models', 'hdris'].includes(kind) || !['1k', '2k', '4k'].includes(res))
    throw new Error(USAGE);
  if (typeof id !== 'string' || !id || /[^A-Za-z0-9_]/.test(id) || RESERVED.test(id))
    throw new Error('Invalid Poly Haven asset ID');
}

export function planFiles(kind, res, id, filesJson) {
  checkVariant(kind, res, id);
  function plan(file, selector, remote = resolveFile(filesJson, selector)) {
    if (!Number.isSafeInteger(remote.size) || remote.size <= 0) throw new Error('Invalid upstream file size');
    return { path: `${PREFIX}/${kind}/${id}/${file}`, selector, url: remote.url, size: remote.size, locked: selector !== null };
  }
  if (kind === 'textures') {
    return [['Diffuse', 'diff'], ['nor_gl', 'nor_gl'], ['arm', 'arm']]
      .map(([key, short]) => plan(`${id}_${short}_${res}.jpg`, [key, res, 'jpg']));
  }
  if (kind === 'hdris') return [plan(`${id}_${res}.hdr`, ['hdri', res, 'hdr'])];

  const gltf = ['gltf', res, 'gltf'];
  const description = resolveFile(filesJson, gltf);
  const filename = path.posix.basename(validateUrl(description.url).pathname);
  if (!/^[\w-]+\.gltf$/.test(filename) || RESERVED.test(filename))
    throw new Error('Unsafe model description filename');
  if (!description.include || typeof description.include !== 'object' || Array.isArray(description.include))
    throw new Error('Missing model includes');
  const dependencies = Object.keys(description.include);
  if (!dependencies.length) throw new Error('Missing model includes');
  return [plan(filename, null, description), ...dependencies.map(relative => {
    if (!/^(?:[\w-]+\.bin|textures\/[\w-]+\.jpg)$/.test(relative) || RESERVED.test(path.posix.basename(relative)))
      throw new Error('Unsafe or unsupported model include: ' + JSON.stringify(relative));
    return plan(relative, [...gltf, 'include', relative]);
  })];
}

function creditLine(kind, id, info) {
  const name = info.name ?? id;
  const authors = Object.keys(info.authors ?? {}).join(', ');
  if (typeof name !== 'string' || /[\r\n\u0000]/.test(name + authors))
    throw new Error('Invalid upstream attribution');
  return `- ${kind.slice(0, -1)} \`${id}\` (${name}) by ${authors}: https://polyhaven.com/a/${id}`;
}

function makeDirectory(directory, undo) {
  if (fs.existsSync(directory)) return;
  makeDirectory(path.dirname(directory), undo);
  fs.mkdirSync(directory);
  undo.push(() => fs.rmdirSync(directory));
}

function publish(root, staging, plans, lockPath, creditsPath, newCredits) {
  const undo = [];
  try {
    for (const [index, file] of plans.entries()) {
      const dest = safePath(root, file.path);
      makeDirectory(path.dirname(dest), undo);
      fs.linkSync(path.join(staging, String(index)), dest);
      undo.push(() => fs.unlinkSync(dest));
    }
    if (newCredits) {
      fs.renameSync(path.join(staging, 'credits-new'), creditsPath);
      undo.push(() => fs.renameSync(path.join(staging, 'credits-original'), creditsPath));
    }
    // The manifest is the last atomic rename. An earlier failure keeps the old lock.
    fs.renameSync(path.join(staging, 'manifest'), lockPath);
  } catch (error) {
    const errors = [error];
    for (const restore of undo.reverse()) {
      try { restore(); } catch (rollbackError) { errors.push(rollbackError); }
    }
    if (errors.length > 1) throw new AggregateError(errors, 'Asset installation failed and rollback was incomplete');
    throw error;
  }
}

export async function main(args = process.argv.slice(2), { root = ROOT, fetcher = fetch, log = console.log } = {}) {
  const { values, positionals } = parseArgs({ args, allowPositionals: true, options: {
    kind: { type: 'string' }, res: { type: 'string' }, purpose: { type: 'string' }, 'dry-run': { type: 'boolean' },
  } });
  const [command, ...ids] = positionals;
  const { kind, res, purpose } = values;
  if (command !== 'add' || !ids.length || purpose !== undefined && !purpose.trim()) throw new Error(USAGE);
  for (const id of ids) checkVariant(kind, res, id);
  if (new Set(ids.map(id => id.toLowerCase())).size !== ids.length) throw new Error('Duplicate asset ID');

  const lockPath = safePath(root, 'tools/assets.lock.json');
  const creditsPath = safePath(root, `${PREFIX}/CREDITS.md`);
  const lockBefore = fs.readFileSync(lockPath);
  const creditsBefore = fs.readFileSync(creditsPath);
  const manifest = validateManifest(JSON.parse(lockBefore), root);
  const knownPaths = new Set(manifest.files.map(file => file.path.toLowerCase()));
  const knownCredits = new Set(creditsBefore.toString().split(/\r?\n/));
  const plans = [], credits = [];
  const metadata = async relative => (await request(`${API}/${relative}`, { fetcher, timeout: 60000 })).json();
  for (const id of ids) {
    const filesJson = await metadata(`files/${id}`);
    for (const file of planFiles(kind, res, id, filesJson)) {
      if (knownPaths.has(file.path.toLowerCase())) throw new Error('Duplicate asset destination: ' + file.path);
      knownPaths.add(file.path.toLowerCase());
      plans.push({ ...file, id });
    }
    if (!values['dry-run']) {
      const info = await metadata(`info/${id}`);
      const line = creditLine(kind, id, info);
      if (!knownCredits.has(line)) credits.push(line);
    }
  }
  for (const file of plans) {
    if (fs.existsSync(safePath(root, file.path))) throw new Error('Asset destination already exists: ' + file.path);
  }

  if (values['dry-run']) {
    for (const file of plans) log(JSON.stringify(file));
    log(`Dry run: ${plans.length} files, ${plans.reduce((total, file) => total + file.size, 0)} bytes`);
    return 0;
  }

  // Stage on the same volume and serialize writers before publishing any files.
  const staging = safePath(root, 'tools/.lock-polyhaven-add');
  fs.mkdirSync(staging);
  try {
    const entries = [];
    for (const [index, file] of plans.entries()) {
      const result = await request(file.url, { fetcher });
      const downloaded = Buffer.from(await result.arrayBuffer());
      if (downloaded.length !== file.size) throw new Error('Upstream file size changed: ' + file.path);
      const data = file.path.endsWith('.jpg') ? sanitizeJpegProcessingHistory(downloaded) : downloaded;
      fs.writeFileSync(path.join(staging, String(index)), data);
      if (!file.locked) continue;
      const entry = { path: file.path, asset: file.id, sourcePage: `https://polyhaven.com/a/${file.id}`,
        license: 'CC0-1.0', selector: file.selector, bytes: data.length, sha256: sha256(data), downloadSha256: sha256(downloaded) };
      if (entry.sha256 !== entry.downloadSha256) entry.transform = 'jpeg-processing-history-v1';
      if (purpose !== undefined) entry.purpose = purpose;
      entries.push(entry);
    }
    manifest.files.push(...entries);
    validateManifest(manifest, root);
    fs.writeFileSync(path.join(staging, 'manifest'), JSON.stringify(manifest, null, 2) + '\n');
    if (credits.length) {
      const original = creditsBefore.toString();
      const eol = original.includes('\r\n') ? '\r\n' : '\n';
      const separator = original && !original.endsWith('\n') ? eol : '';
      fs.writeFileSync(path.join(staging, 'credits-original'), creditsBefore);
      fs.writeFileSync(path.join(staging, 'credits-new'), original + separator + credits.join(eol) + eol);
    }
    if (!fs.readFileSync(lockPath).equals(lockBefore) || !fs.readFileSync(creditsPath).equals(creditsBefore))
      throw new Error('Asset lock or credits changed during download; retry with the updated files');
    publish(root, staging, plans, lockPath, creditsPath, credits.length > 0);
    log(`RS_LOCK_ADDED: ${entries.length} files, ${entries.reduce((sum, entry) => sum + entry.bytes, 0)} bytes`);
    return 0;
  } finally {
    fs.rmSync(staging, { recursive: true, force: true });
  }
}

if (process.argv[1] && pathToFileURL(path.resolve(process.argv[1])).href === import.meta.url) {
  main().then(code => { process.exitCode = code; }).catch(error => {
    console.error(error.message);
    process.exitCode = 1;
  });
}
