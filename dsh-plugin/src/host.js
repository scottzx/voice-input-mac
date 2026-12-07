import { createBridgeClient } from './bridge.js';
import { contribution, METHODS, SERVICE } from './contract.js';

export const name = 'voice-input-mac';
export const inject = ['typert'];

export function apply(ctx) {
  const client = createBridgeClient();
  const service = {};
  for (const method of METHODS) {
    service[method] = (input, signal) => client[method](input, signal);
  }
  service.typertRemote = Object.freeze({ service, serviceKey: SERVICE, namespace: SERVICE });

  ctx.effect(() => ctx.reflect.provide(SERVICE, service));
  ctx.effect(() => ctx.typert.register({
    ...contribution,
    face: 'host',
    schemas: [],
    model: { services: [], events: [], objects: [] },
    invocations: contribution.descriptors,
  }));
}
