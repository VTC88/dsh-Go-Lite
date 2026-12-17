// Opens a hosted-link blob the app sealed, the way a browser does: WebCrypto
// AES-GCM, then DecompressionStream('gzip'). Prints the file text as JSON.
//
//   node open_blob.mjs <blob-file> <base64url-key>

import { readFileSync } from 'node:fs';

const [blobPath, keyText] = process.argv.slice(2);
const bytes = new Uint8Array(readFileSync(blobPath));
const raw = Buffer.from(keyText.replace(/-/g, '+').replace(/_/g, '/'), 'base64');
if (String.fromCharCode(...bytes.slice(0, 4)) !== 'DSG1') throw new Error('magic');
const key = await crypto.subtle.importKey('raw', raw, { name: 'AES-GCM' }, false, ['decrypt']);
const plain = await crypto.subtle.decrypt({ name: 'AES-GCM', iv: bytes.slice(4, 16) }, key, bytes.slice(16));
const text = await new Response(new Blob([plain]).stream().pipeThrough(new DecompressionStream('gzip'))).text();

process.stdout.write(JSON.stringify({ text }));
