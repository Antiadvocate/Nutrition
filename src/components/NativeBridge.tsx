import { useEffect, useMemo, useRef } from 'react';
import { format } from 'date-fns';
import { useStore } from '../store/StoreContext';
import { getConfig, subscribeConfig, type AIConfig } from '../lib/openrouter';
import { haptic, isNativeApp, onNativeInbox, postNative } from '../lib/native';

/**
 * Keeps the iOS shell in step with the store: hands it the OpenRouter config
 * (so the widget's capture can call the model), today's totals (for the widget)
 * and the theme, and takes in meals logged natively. Renders nothing, and does
 * nothing on the plain web.
 */
export function NativeBridge() {
  const { state, ingestNative } = useStore();
  const native = useMemo(isNativeApp, []);

  // Latest ingest function, so the inbox listener is attached once.
  const ingestRef = useRef(ingestNative);
  ingestRef.current = ingestNative;

  useEffect(() => {
    if (!native) return;
    const sendConfig = (c: AIConfig) =>
      postNative({
        type: 'config',
        apiKey: c.apiKey,
        visionModel: c.visionModel,
        textModel: c.textModel,
        useVisionForAll: c.useVisionForAll,
      });
    sendConfig(getConfig());
    const unsubscribe = subscribeConfig(sendConfig);

    const off = onNativeInbox(items => {
      const { stored } = ingestRef.current(items);
      if (stored.length) postNative({ type: 'ack', ids: stored });
    });
    // Listening now: ask for anything that arrived while the app was closed.
    postNative({ type: 'ready' });

    return () => {
      unsubscribe();
      off();
    };
  }, [native]);

  // A short soft buzz on every control, the way native buttons feel. One
  // listener here rather than a call in every component.
  useEffect(() => {
    if (!native) return;
    let last = 0;
    const onClick = (event: MouseEvent) => {
      const target = event.target as Element | null;
      const control = target?.closest?.('button, a[href], [role="button"], label, summary, select, input[type="checkbox"], input[type="radio"]');
      if (!control || (control as HTMLButtonElement).disabled) return;
      const now = performance.now();
      if (now - last < 60) return; // a label click re-fires on its input
      last = now;
      haptic('tap');
    };
    document.addEventListener('click', onClick, { capture: true });
    return () => document.removeEventListener('click', onClick, { capture: true });
  }, [native]);

  useEffect(() => {
    if (native) postNative({ type: 'theme', theme: state.theme });
  }, [native, state.theme]);

  // The widget shows the real today, whatever day is open on screen.
  const todayKey = format(new Date(), 'yyyy-MM-dd');
  const today = state.days?.[todayKey];
  useEffect(() => {
    if (!native) return;
    const entries = today?.entries || [];
    const totals = entries.reduce(
      (acc, e) => ({
        calories: acc.calories + (Number(e.calories) || 0),
        protein: acc.protein + (Number(e.protein) || 0),
        carbs: acc.carbs + (Number(e.carbs) || 0),
        fats: acc.fats + (Number(e.fats) || 0),
      }),
      { calories: 0, protein: 0, carbs: 0, fats: 0 },
    );
    const profileId = state.dayProfiles?.[new Date().getDay()];
    const targets = state.profiles?.find(p => p.id === profileId)?.macros;
    // Entries are stored newest first.
    const last = entries[0];
    postNative({
      type: 'summary',
      dateKey: todayKey,
      ...totals,
      targetCalories: targets?.calories || 0,
      targetProtein: targets?.protein || 0,
      count: entries.length,
      lastName: last?.simpleName,
      lastEmoji: last?.emoji,
      lastTime: last?.time,
    });
  }, [native, todayKey, today, state.profiles, state.dayProfiles]);

  return null;
}
