import type { FastifyCorsOptions } from "@fastify/cors";

// Credentials are allowed only from the web app and its store subdomains (slug.easymeds.ng, slug.localhost:3000).
// "methods" must be listed: the plugin's default is GET, HEAD and POST only, so without PATCH, PUT and DELETE the
// browser's preflight succeeds (204) but the real request is never sent, and the web app reports "could not reach
// the server".
export function corsOptions(webOrigin: string): FastifyCorsOptions {
  const root = new URL(webOrigin).host;
  return {
    credentials: true,
    methods: ["GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"],
    origin: (origin, cb) => {
      if (!origin) return cb(null, true);
      let host: string;
      try {
        host = new URL(origin).host;
      } catch {
        return cb(null, false);
      }
      cb(null, host === root || host.endsWith(`.${root}`));
    },
  };
}
