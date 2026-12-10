/** Admin SDK wiring for push.ts, shared by rooms (index.ts) and friends (friendsApi.ts). Token values are never logged. */
import { FieldValue, getFirestore } from "firebase-admin/firestore";
import { getMessaging, MulticastMessage } from "firebase-admin/messaging";
import { logger } from "firebase-functions";
import type { PushDeps } from "./push";

export const pushTokens = (uid: string) => getFirestore().collection("pushTokens").doc(uid);

export const pushDeps: PushDeps = {
  async getTokens(uid: string) {
    const t = (await pushTokens(uid).get()).data()?.tokens;
    return Array.isArray(t) ? t.filter((x): x is string => typeof x === "string") : [];
  },
  send: (msg) => getMessaging().sendEachForMulticast(msg as MulticastMessage),
  async removeTokens(uid: string, dead: string[]) {
    await pushTokens(uid).set({ tokens: FieldValue.arrayRemove(...dead) }, { merge: true });
  },
  log: (msg: string, extra?: Record<string, unknown>) => logger.info(msg, extra),
};
