/**
 * The iOS shell. When this page runs inside the native app, WKWebView exposes
 * `window.webkit.messageHandlers.native`; on the plain web it doesn't, and
 * every function here does nothing.
 *
 * Native code lives in ios/App (Bridge.swift is the other end of this file).
 */

type NativeMessage =
  | { type: 'ready' }
  | { type: 'config'; apiKey: string; visionModel: string; textModel: string; useVisionForAll: boolean }
  | {
      type: 'summary';
      dateKey: string;
      calories: number;
      protein: number;
      carbs: number;
      fats: number;
      targetCalories: number;
      targetProtein: number;
      count: number;
      lastName?: string;
      lastEmoji?: string;
      lastTime?: string;
    }
  | { type: 'ack'; ids: string[] }
  | { type: 'theme'; theme: 'light' | 'dark' }
  | { type: 'capture'; mode: 'photo' | 'text' }
  | { type: 'haptic'; kind: HapticKind };

/** tap: a short soft buzz. select: a tick. The rest are the system's notification patterns. */
export type HapticKind = 'tap' | 'select' | 'success' | 'warning' | 'error';

/** A meal logged from the widget or Siri while the web app wasn't looking. */
export type NativeInboxItem = {
  id: string;
  dateKey: string;
  time: string;
  ts: number;
  description: string;
  source: 'widget' | 'siri' | string;
  /** The model's raw food object; absent when it couldn't be analysed. */
  nutrition?: Record<string, unknown>;
  /** Logged without numbers after repeated failures, so the meal isn't lost. */
  unmeasured?: boolean;
};

function handler(): { postMessage: (m: unknown) => void } | null {
  const w = window as any;
  return w?.webkit?.messageHandlers?.native ?? null;
}

export const isNativeApp = () => handler() !== null;

export function postNative(message: NativeMessage) {
  try {
    handler()?.postMessage(message);
  } catch (e) {
    console.warn('Native bridge message failed:', e);
  }
}

/** A haptic, in the iOS app only. WKWebView has no vibration API of its own. */
export function haptic(kind: HapticKind = 'tap') {
  if (handler()) postNative({ type: 'haptic', kind });
}

/** Calls back with meals the native side is holding. Returns an unsubscribe. */
export function onNativeInbox(fn: (items: NativeInboxItem[]) => void) {
  const listener = (event: Event) => {
    const detail = (event as CustomEvent).detail;
    if (Array.isArray(detail)) fn(detail as NativeInboxItem[]);
  };
  window.addEventListener('native-inbox', listener);
  return () => window.removeEventListener('native-inbox', listener);
}
