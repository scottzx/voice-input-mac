/** Shared Typert RPC contract between DSH Host and browser client. */
export const PACKAGE = '@1agents/dsh-plugin-voice-input-mac';
export const SERVICE = 'voiceInputMac';
export const NS = 'voice-input-mac';
export const METHODS = ['health', 'start', 'pushAudio', 'stop', 'cancel', 'poll', 'setDevice', 'openSettings'];

function objectOf(value) {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return {};
  return value;
}

function resultOf(value) {
  if (value && typeof value === 'object' && (value.ok === true || value.ok === false)) return value;
  throw new Error('VoiceInputMac 返回了无法识别的结果');
}

const codec = (label, parse) => ({
  mode: 'strict',
  typeSymbol: `${PACKAGE}#${label}`,
  create: () => ({ parse }),
});

export const contribution = {
  package: PACKAGE,
  descriptors: METHODS.map((method) => ({
    id: `${PACKAGE}#${method}`,
    service: SERVICE,
    namespace: SERVICE,
    method,
    invocation: { kind: 'direct' },
    cancellation: { parameter: 'signal' },
    parameters: [
      { name: 'input', wire: 'input', source: 'json', codec: codec('Input', objectOf) },
    ],
    result: codec('Result', resultOf),
  })),
};
