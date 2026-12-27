'use strict';
// Distroless has no curl or wget, so Node checks its own /health endpoint.
fetch(`http://127.0.0.1:${process.env.PORT}/health`, { signal: AbortSignal.timeout(2500) })
  .then((r) => process.exit(r.ok ? 0 : 1), () => process.exit(1));
