// SPDX-License-Identifier: AGPL-3.0-only
/**
 * Page-side passkey flows: background call → WebAuthn ceremony → background call. The PRF output
 * is sent once (base64url) and its bytes are wiped right after; the AMK stays in the background.
 */
import type { StatusData, UiRequest } from "../lib/messages.ts";
import type { EnrollBeginData, PasskeyListData, UnlockBeginData } from "../lib/passkeys.ts";
import { assertPasskey, b64, type CredentialsLike, createPasskey } from "./webauthn.ts";

export type Call = <T>(req: UiRequest) => Promise<T>;

/** Adds a passkey: master password check, `create()` (+ `get()` if needed), store the slot. */
export async function enrollPasskey(
  creds: CredentialsLike,
  call: Call,
  password: string,
): Promise<PasskeyListData> {
  const begin = await call<EnrollBeginData>({ type: "passkey.enrollBegin", password });
  let created: Awaited<ReturnType<typeof createPasskey>>;
  try {
    created = await createPasskey(creds, begin);
  } catch (err) {
    await call({ type: "passkey.enrollCancel" }).catch(() => undefined);
    throw err;
  }
  try {
    return await call<PasskeyListData>({
      type: "passkey.enrollFinish",
      ticket: begin.ticket,
      credentialId: b64(created.credentialId),
      prfOutput: b64(created.prfOutput),
      attachment: created.attachment,
    });
  } finally {
    created.prfOutput.fill(0);
  }
}

/** Unlocks with a passkey: one `get()` over every enrolled credential, then the AMK path. */
export async function unlockWithPasskey(creds: CredentialsLike, call: Call): Promise<StatusData> {
  const begin = await call<UnlockBeginData>({ type: "passkey.unlockBegin" });
  const got = await assertPasskey(creds, begin);
  try {
    return await call<StatusData>({
      type: "passkey.unlock",
      credentialId: got.credentialId,
      prfOutput: b64(got.prfOutput),
    });
  } finally {
    got.prfOutput.fill(0);
  }
}
