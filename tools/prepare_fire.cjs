// Convert PagDev's CC0 32-bit PCM fireplace recording into a short action sound.
// Usage: node tools/prepare_fire.cjs <downloaded fire.wav>
const fs = require('fs');
const source = fs.readFileSync(process.argv[2]);
let format, data;
for (let offset = 12; offset + 8 <= source.length;) {
  const size = source.readUInt32LE(offset + 4);
  const id = source.toString('ascii', offset, offset + 4);
  if (id === 'fmt ') format = source.subarray(offset + 8, offset + 8 + size);
  if (id === 'data') data = source.subarray(offset + 8, offset + 8 + size);
  offset += 8 + size + size % 2;
}
if (!format || !data || format.readUInt16LE(0) !== 1 || format.readUInt16LE(14) !== 32) throw Error('Expected PCM32 WAV');
const channels = format.readUInt16LE(2), rate = format.readUInt32LE(4);
const frames = Math.min(rate * 3, Math.floor(data.length / (channels * 4)));
const pcm = Buffer.alloc(frames * channels * 2);
for (let frame = 0; frame < frames; frame++) {
  const fade = Math.min(1, frame / (rate * 0.03), (frames - 1 - frame) / (rate * 0.35));
  for (let c = 0; c < channels; c++) {
    const i = frame * channels + c;
    pcm.writeInt16LE(Math.max(-32768, Math.min(32767, Math.round(data.readInt32LE(i * 4) / 65536 * fade))), i * 2);
  }
}
const header = Buffer.alloc(44);
header.write('RIFF'); header.writeUInt32LE(36 + pcm.length, 4); header.write('WAVEfmt ', 8);
header.writeUInt32LE(16, 16); header.writeUInt16LE(1, 20); header.writeUInt16LE(channels, 22);
header.writeUInt32LE(rate, 24); header.writeUInt32LE(rate * channels * 2, 28);
header.writeUInt16LE(channels * 2, 32); header.writeUInt16LE(16, 34);
header.write('data', 36); header.writeUInt32LE(pcm.length, 40);
fs.mkdirSync('assets/audio/sfx/pagdev', { recursive: true });
fs.writeFileSync('assets/audio/sfx/pagdev/fire_short.wav', Buffer.concat([header, pcm]));
