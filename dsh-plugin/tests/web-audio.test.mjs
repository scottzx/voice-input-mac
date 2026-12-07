import test from 'node:test';
import assert from 'node:assert/strict';
import { createResampler, float32ToPcm16Base64, computeRms } from '../src/web-audio.js';

test('resamples 48kHz to 16kHz continuously without sample count drift', () => {
  const resample = createResampler(48000, 16000);
  const chunkA = new Float32Array(4800).fill(0.5);
  const chunkB = new Float32Array(4800).fill(-0.25);

  const outA = resample(chunkA);
  const outB = resample(chunkB);

  assert.equal(outA.length, 1600);
  assert.equal(outB.length, 1600);
  assert.ok(Math.abs(outA[10] - 0.5) < 1e-4);
  assert.ok(Math.abs(outB[10] - (-0.25)) < 1e-4);
});

test('encodes Float32 samples to little-endian PCM16 base64 accurately', () => {
  const samples = Float32Array.from([0, 0.5, -0.5, 1.0, -1.0]);
  const b64 = float32ToPcm16Base64(samples);
  const buf = Buffer.from(b64, 'base64');
  assert.equal(buf.length, 10);
  assert.equal(buf.readInt16LE(0), 0);
  assert.equal(buf.readInt16LE(2), 16384);
  assert.equal(buf.readInt16LE(4), -16384);
  assert.equal(buf.readInt16LE(6), 32767);
  assert.equal(buf.readInt16LE(8), -32768);
});

test('computes RMS level', () => {
  assert.equal(computeRms(Float32Array.from([0, 0, 0])), 0);
  assert.ok(Math.abs(computeRms(Float32Array.from([0.5, -0.5, 0.5, -0.5])) - 0.5) < 1e-6);
});
