/** A `fetch` Response carrying `body` as JSON, for stubbing outbound HTTP calls. */
export function jsonResponse(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });
}
