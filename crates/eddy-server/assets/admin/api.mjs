export class UnauthorizedError extends Error {
  constructor() {
    super("Signed out.");
    this.name = "UnauthorizedError";
  }
}

export async function api(method, path, body) {
  const headers = { "x-eddy-admin": "1" };
  if (body !== undefined) {
    headers["content-type"] = "application/json";
  }
  const res = await fetch("/admin/api/" + path, {
    method,
    credentials: "same-origin",
    headers,
    body: body !== undefined ? JSON.stringify(body) : undefined,
  });
  if (res.status === 401 && path !== "login") {
    throw new UnauthorizedError();
  }
  if (!res.ok) {
    let message = res.statusText || "HTTP " + res.status;
    try {
      const data = await res.json();
      if (data && data.error) message = data.error;
    } catch (_) {}
    throw new Error(message);
  }
  return res.status === 204 || res.status === 202 ? null : res.json();
}
