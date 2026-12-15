import { getAuth } from "firebase-admin/auth";
import { getFirestore, Timestamp } from "firebase-admin/firestore";
import { CallableRequest, HttpsError } from "firebase-functions/v2/https";
import { logger } from "firebase-functions";
import { DELETED_ACCOUNT_TTL_MS, deletedAccountBlocks } from "./friends";

const deletedRef = (uid: string) => getFirestore().collection("deletedAccounts").doc(uid);

/**
 * Signed-in uid, rejecting tokens of accounts that ran "Delete my online data"
 * (L7). Callable auth verifies the ID token signature but not revocation, so a
 * deleted account's old token would otherwise work for up to ~1 h.
 */
export async function uidOfChecked(req: CallableRequest): Promise<string> {
  if (!req.auth) throw new HttpsError("unauthenticated", "Sign in first");
  const uid = req.auth.uid;
  const snap = await deletedRef(uid).get();
  if (snap.exists && deletedAccountBlocks(snap.data()?.deletedAtMs, req.auth.token?.auth_time)) {
    throw new HttpsError("unauthenticated", "This account was deleted");
  }
  return uid;
}

/** Record that `uid` deleted its online data, revoke its refresh tokens, then delete the Auth user. */
export async function markAccountDeleted(uid: string, now = Date.now()) {
  await deletedRef(uid).set({
    deletedAtMs: now,
    deletedAt: Timestamp.fromMillis(now),
    expiresAt: Timestamp.fromMillis(now + DELETED_ACCOUNT_TTL_MS), // TTL: tokens live ~1 h
  });
  const auth = getAuth();
  try {
    await auth.revokeRefreshTokens(uid);
  } catch (e) {
    logger.warn("revokeRefreshTokens failed", { error: String((e as Error)?.message ?? e) });
  }
  await auth.deleteUser(uid);
}
