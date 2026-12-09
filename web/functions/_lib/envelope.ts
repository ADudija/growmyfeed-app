// AES-GCM envelope for tokens kept while a post waits. The key for id "k1" is the Pages secret
// SCHEDULE_KEY_k1 (32 random bytes, base64). SCHEDULE_KEY_ACTIVE names the id used for new seals;
// the id used is stored beside every ciphertext, so old keys keep working until rows are rotated.

export interface KeyEnv {
  SCHEDULE_KEY_ACTIVE?: string;
}

const KEY_ID = /^[A-Za-z0-9]{1,16}$/;

function b64(bytes: Uint8Array): string {
  let s = "";
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s);
}

function unb64(text: string): Uint8Array {
  const s = atob(text);
  const out = new Uint8Array(s.length);
  for (let i = 0; i < s.length; i++) out[i] = s.charCodeAt(i);
  return out;
}

async function importKey(env: KeyEnv, keyId: string): Promise<CryptoKey> {
  if (!KEY_ID.test(keyId)) throw new Error("bad key id");
  const raw = (env as unknown as Record<string, string | undefined>)["SCHEDULE_KEY_" + keyId];
  if (!raw) throw new Error("schedule key missing");
  const bytes = unb64(raw);
  if (bytes.length !== 32) throw new Error("schedule key must be 32 bytes");
  return crypto.subtle.importKey("raw", bytes, "AES-GCM", false, ["encrypt", "decrypt"]);
}

export function activeKeyId(env: KeyEnv): string {
  const id = env.SCHEDULE_KEY_ACTIVE;
  if (!id || !KEY_ID.test(id)) throw new Error("SCHEDULE_KEY_ACTIVE not set");
  return id;
}

/// Seals text with the active (or given) key. `context` (the account reference) is bound in, so a ciphertext
/// copied to another row does not open.
export async function seal(env: KeyEnv, plain: string, context: string, keyId = activeKeyId(env)): Promise<{ ciphertext: string; keyId: string }> {
  const key = await importKey(env, keyId);
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const additionalData = new TextEncoder().encode(context);
  const ct = new Uint8Array(await crypto.subtle.encrypt({ name: "AES-GCM", iv, additionalData }, key, new TextEncoder().encode(plain)));
  return { ciphertext: b64(iv) + "." + b64(ct), keyId };
}

export async function open(env: KeyEnv, ciphertext: string, keyId: string, context: string): Promise<string> {
  const key = await importKey(env, keyId);
  const [ivPart, ctPart] = ciphertext.split(".");
  if (!ivPart || !ctPart) throw new Error("bad ciphertext");
  const additionalData = new TextEncoder().encode(context);
  const plain = await crypto.subtle.decrypt({ name: "AES-GCM", iv: unb64(ivPart), additionalData }, key, unb64(ctPart));
  return new TextDecoder().decode(plain);
}

/// Re-seals one value under another key (rotation).
export async function reseal(env: KeyEnv, ciphertext: string, fromKeyId: string, toKeyId: string, context: string) {
  return seal(env, await open(env, ciphertext, fromKeyId, context), context, toKeyId);
}
