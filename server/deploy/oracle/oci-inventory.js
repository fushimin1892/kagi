'use strict';

const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

function readConfig() {
  const c = {};
  for (const line of fs.readFileSync(path.join(os.homedir(), '.oci', 'config'), 'utf8').split(/\r?\n/)) {
    const m = /^\s*([a-z_]+)\s*=\s*(.+?)\s*$/.exec(line);
    if (m) c[m[1]] = m[2];
  }
  return { ...c, key: fs.readFileSync(c.key_file.replace(/^~/, os.homedir()), 'utf8') };
}

const cfg = readConfig();
const core = `iaas.${cfg.region}.oraclecloud.com`;
const identity = `identity.${cfg.region}.oraclecloud.com`;

async function call(host, method, pathAndQuery) {
  const date = new Date().toUTCString();
  const headers = { date, host };
  const signed = ['(request-target)', 'date', 'host'];
  const target = `${method.toLowerCase()} ${pathAndQuery}`;
  const signingString = signed.map((h) => (h === '(request-target)' ? `(request-target): ${target}` : `${h}: ${headers[h]}`)).join('\n');
  const signature = crypto.createSign('RSA-SHA256').update(signingString).sign(cfg.key, 'base64');
  headers.authorization = `Signature version="1",keyId="${cfg.tenancy}/${cfg.user}/${cfg.fingerprint}",algorithm="rsa-sha256",headers="${signed.join(' ')}",signature="${signature}"`;
  const res = await fetch(`https://${host}${pathAndQuery}`, { method, headers, signal: AbortSignal.timeout(30000) });
  const text = await res.text();
  if (!res.ok) throw new Error(`${res.status} ${text.slice(0, 200)}`);
  return text ? JSON.parse(text) : null;
}

const q = (o) => Object.entries(o).map(([k, v]) => `${k}=${encodeURIComponent(v)}`).join('&');

async function main() {
  const comps = [{ id: cfg.tenancy, name: '(root)' }, ...(await call(identity, 'GET', `/20160918/compartments?${q({ compartmentId: cfg.tenancy, compartmentIdInSubtree: true, lifecycleState: 'ACTIVE' })}`)).map((c) => ({ id: c.id, name: c.name }))];
  const ads = await call(identity, 'GET', `/20160918/availabilityDomains?${q({ compartmentId: cfg.tenancy })}`);
  const out = { compartments: comps.map((c) => c.name) };
  for (const c of comps) {
    const cid = c.id;
    const list = async (p, extra = {}) => call(core, 'GET', `${p}?${q({ compartmentId: cid, ...extra })}`);
    const sec = {};
    sec.instances = (await list('/20160918/instances')).filter((i) => i.lifecycleState !== 'TERMINATED').map((i) => ({ name: i.displayName, state: i.lifecycleState, shape: i.shape, id: i.id }));
    sec.bootVolumes = [];
    sec.bootAttachments = [];
    for (const ad of ads) {
      sec.bootVolumes.push(...(await list('/20160918/bootVolumes', { availabilityDomain: ad.name })).filter((v) => v.lifecycleState !== 'TERMINATED').map((v) => ({ name: v.displayName, gb: v.sizeInGBs, state: v.lifecycleState, id: v.id })));
      sec.bootAttachments.push(...(await list('/20160918/bootVolumeAttachments/', { availabilityDomain: ad.name })).filter((a) => a.lifecycleState === 'ATTACHED').map((a) => ({ boot: a.bootVolumeId, instance: a.instanceId })));
    }
    sec.blockVolumes = (await list('/20160918/volumes')).filter((v) => v.lifecycleState !== 'TERMINATED').map((v) => ({ name: v.displayName, gb: v.sizeInGBs, state: v.lifecycleState, id: v.id }));
    sec.bootVolumeBackups = (await list('/20160918/bootVolumeBackups')).filter((v) => v.lifecycleState !== 'TERMINATED').map((v) => ({ name: v.displayName, state: v.lifecycleState, id: v.id }));
    sec.volumeBackups = (await list('/20160918/volumeBackups')).filter((v) => v.lifecycleState !== 'TERMINATED').map((v) => ({ name: v.displayName, state: v.lifecycleState, id: v.id }));
    sec.vcns = (await list('/20160918/vcns')).filter((v) => v.lifecycleState !== 'TERMINATED').map((v) => ({ name: v.displayName, cidr: v.cidrBlock, id: v.id }));
    sec.subnets = (await list('/20160918/subnets')).filter((v) => v.lifecycleState !== 'TERMINATED').map((v) => ({ name: v.displayName, vcn: v.vcnId, id: v.id }));
    sec.internetGateways = (await list('/20160918/internetGateways')).map((v) => ({ name: v.displayName, vcn: v.vcnId, id: v.id }));
    sec.natGateways = (await list('/20160918/natGateways')).map((v) => ({ name: v.displayName, vcn: v.vcnId, id: v.id }));
    sec.reservedPublicIps = (await list('/20160918/publicIps', { scope: 'REGION', lifetime: 'RESERVED' })).map((v) => ({ ip: v.ipAddress, assigned: !!v.assignedEntityId, id: v.id }));
    sec.images = (await list('/20160918/images', { sortBy: 'TIMECREATED' })).filter((i) => i.compartmentId === cid).map((i) => ({ name: i.displayName, id: i.id }));
    out[c.name] = Object.fromEntries(Object.entries(sec).filter(([, v]) => v.length));
  }
  const keys = await call(identity, 'GET', `/20160918/users/${cfg.user}/apiKeys`);
  out.apiKeys = keys.map((k) => ({ fingerprint: k.fingerprint, state: k.lifecycleState, created: k.timeCreated, inUse: k.fingerprint === cfg.fingerprint }));
  console.log(JSON.stringify(out, null, 2));
}

main().catch((err) => { console.error(`失敗: ${err.message}`); process.exitCode = 1; });
