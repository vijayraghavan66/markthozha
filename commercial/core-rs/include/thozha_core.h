// Thozha shared core — stable C ABI (protocol v1).
// One JSON-in/JSON-out entry point so the same envelope works over FFI and,
// later, authenticated local IPC. See commercial/docs/PLATFORM_ADAPTERS.md.
#ifndef THOZHA_CORE_H
#define THOZHA_CORE_H
#ifdef __cplusplus
extern "C" {
#endif

/// Returns the protocol version implemented by this library.
unsigned int thozha_core_protocol_version(void);

/// Handles one request: {"v":1,"op":"...", ...}. Returns a heap-allocated UTF-8
/// JSON response that MUST be released with thozha_core_free. Never returns NULL.
char *thozha_core_call(const char *request_json);

void thozha_core_free(char *response);

#ifdef __cplusplus
}
#endif
#endif
