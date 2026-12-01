/**
 * Typert Remote protocol v1 markers, written without importing the protocol
 * package.
 *
 * A profile plugin is linked into `<profile>/node_modules`, but Node resolves
 * its bare imports from the plugin's real directory, where no
 * `@deepseek-ai/*` package exists. The two pieces the Gateway's SRC (source)
 * discovery reads are small, versioned wire contracts, so this module writes
 * them directly and documents the exact contract:
 *
 * 1. `typertRemote` — the visible Service-to-Gateway binding. The Gateway
 *    requires `{ service, serviceKey, namespace }` with `service` being the
 *    very object registered under `serviceKey` and `namespace` a string
 *    (`dsh-api-gateway` `readBinding()`).
 * 2. The `@deepseek-ai/dsh-typert-protocol/remote-methods` prototype
 *    descriptor — `{ version: 1, methods: [{ method, exportName?, mode?,
 *    invocation }] }`. Its `version` is checked on every read, so a future
 *    protocol revision fails loudly instead of being misread.
 *
 * `SRC` endpoints are the documented fallback for Remote methods that never had
 * a strict generated definition: the Gateway derives the wire signature from
 * the prototype method's parameter names and validates every argument as
 * JSON. Method parameters must therefore be unique plain identifiers with no
 * defaults, rest, or destructuring, and the optional cancellation parameter
 * must be named `signal` and be last.
 *
 * @see /root/.nvm/versions/node/v24.21.0/lib/node_modules/@deepseek-ai/dsh/docs/api-gateway.md
 * @see /root/.nvm/versions/node/v24.21.0/lib/node_modules/@deepseek-ai/dsh/docs/subsystems/typert.md
 */

/** Prototype property the generated protocol reads its method markers from. */
export const REMOTE_METHOD_DESCRIPTOR = '@deepseek-ai/dsh-typert-protocol/remote-methods'

/** Descriptor revision this module writes and the Gateway accepts. */
export const REMOTE_METHOD_DESCRIPTOR_VERSION = 1

/**
 * Attach the `typertRemote` binding to one Service instance.
 * @param {object} service - the object registered under `serviceKey`.
 * @param {string} serviceKey - exact Cordis service key.
 * @param {string} [namespace] - wire namespace; defaults to the service key.
 * @returns {object} the same service.
 */
export function bindTypertRemote(service, serviceKey, namespace = serviceKey) {
  Object.defineProperty(service, 'typertRemote', {
    configurable: false,
    enumerable: true,
    writable: false,
    value: Object.freeze({ service, serviceKey, namespace }),
  })
  return service
}

/**
 * Mark public instance methods of one class as direct (`invocation.kind:
 * 'direct'`) Remote endpoints.
 * @param {object} prototype - class prototype owning the methods.
 * @param {ReadonlyArray<{method: string, exportName?: string}>} endpoints - methods to export.
 * @returns {void}
 */
export function markRemoteMethods(prototype, endpoints) {
  if (Object.hasOwn(prototype, REMOTE_METHOD_DESCRIPTOR)) return
  const methods = endpoints.map(({ method, exportName }) => {
    if (typeof prototype[method] !== 'function') {
      throw new TypeError(`pocket-translate: Remote marker ${JSON.stringify(method)} has no prototype method`)
    }
    return Object.freeze({
      method,
      ...(exportName === undefined || exportName === method ? {} : { exportName }),
      invocation: Object.freeze({ kind: 'direct' }),
    })
  })
  Object.defineProperty(prototype, REMOTE_METHOD_DESCRIPTOR, {
    configurable: false,
    enumerable: false,
    writable: false,
    value: Object.freeze({ version: REMOTE_METHOD_DESCRIPTOR_VERSION, methods: Object.freeze(methods) }),
  })
}

/**
 * Read back this module's own markers; used by the offline self-check so a
 * broken prototype is caught before the Loader mounts the plugin.
 * @param {object} prototype - class prototype.
 * @returns {ReadonlyArray<{method: string, exportName?: string}>}
 */
export function remoteEndpointsOf(prototype) {
  const descriptor = Object.getOwnPropertyDescriptor(prototype, REMOTE_METHOD_DESCRIPTOR)
  if (descriptor === undefined) return []
  const value = descriptor.value
  if (value === null || typeof value !== 'object' || value.version !== REMOTE_METHOD_DESCRIPTOR_VERSION
    || !Array.isArray(value.methods)) {
    throw new TypeError('pocket-translate: Remote method descriptor is malformed')
  }
  return value.methods.map(({ method, exportName }) => ({ method, ...(exportName === undefined ? {} : { exportName }) }))
}
