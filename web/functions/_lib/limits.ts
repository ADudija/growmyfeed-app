// Rate limits and bounded body reads shared by core, jobs and feedback.

/// Cloudflare's Rate Limiting binding: counts atomically per location, windows of 10 or 60 seconds only.
export interface RateLimitBinding {
  limit(options: { key: string }): Promise<{ success: boolean }>;
}

/// Optional bindings. Where one is missing (Pages cannot bind it, local tests) only the hourly counters apply.
export interface LimitEnv {
  RL_UPLOAD?: RateLimitBinding;
  RL_SCHEDULED_UPLOAD?: RateLimitBinding;
  RL_FEEDBACK?: RateLimitBinding;
  RL_LICENSE?: RateLimitBinding;
}

/// True when the burst limit says no. A binding that errors lets the call through to the counters, which still cap it.
export async function burstLimited(binding: RateLimitBinding | undefined, key: string): Promise<boolean> {
  if (!binding) return false;
  try {
    return !(await binding.limit({ key })).success;
  } catch {
    return false;
  }
}

/// Reads the request body, never holding more than max bytes. Null when it is bigger, whatever Content-Length said.
export async function readLimited(req: Request, max: number): Promise<Uint8Array | null> {
  if (!req.body) return new Uint8Array(0);
  const reader = req.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.length;
    if (total > max) {
      await reader.cancel().catch(() => {});
      return null;
    }
    chunks.push(value);
  }
  const out = new Uint8Array(total);
  let at = 0;
  for (const c of chunks) { out.set(c, at); at += c.length; }
  return out;
}
