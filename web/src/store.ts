/* ============================================================================
 * VoltClamp — tiny reactive store + event emitter (~1KB, no framework).
 * FE_1 owns. Used by the shell and available to panels via PanelContext.
 * ==========================================================================*/

export type Listener<T> = (state: T, prev: T) => void;
export type Selector<T, S> = (state: T) => S;

/** Minimal immutable-ish reactive store with subscribe + selector. */
export class Store<T extends object> {
  private state: T;
  private listeners = new Set<Listener<T>>();

  constructor(initial: T) {
    this.state = initial;
  }

  /** Current snapshot (do not mutate directly — use set/patch). */
  get(): T {
    return this.state;
  }

  /** Replace state with a shallow patch and notify subscribers. */
  patch(part: Partial<T>): void {
    const prev = this.state;
    const next = { ...this.state, ...part };
    this.state = next;
    this.emit(next, prev);
  }

  /** Update with a producer function receiving the current state. */
  update(producer: (state: T) => Partial<T>): void {
    this.patch(producer(this.state));
  }

  /** Subscribe to all changes. Returns an unsubscribe function. */
  subscribe(fn: Listener<T>): () => void {
    this.listeners.add(fn);
    return () => {
      this.listeners.delete(fn);
    };
  }

  /**
   * Subscribe to a derived slice; fires only when the selected value changes
   * (strict equality). Fires once immediately with the current value.
   */
  select<S>(selector: Selector<T, S>, fn: (value: S) => void): () => void {
    let current = selector(this.state);
    fn(current);
    return this.subscribe((state) => {
      const next = selector(state);
      if (next !== current) {
        current = next;
        fn(next);
      }
    });
  }

  private emit(next: T, prev: T): void {
    for (const fn of [...this.listeners]) {
      try {
        fn(next, prev);
      } catch (err) {
        // A misbehaving subscriber must not break the notify loop.
        console.error("[store] listener error", err);
      }
    }
  }
}

/** Lightweight typed event bus for cross-cutting UI events (toasts etc.). */
export class Emitter<E extends Record<string, unknown>> {
  private map = new Map<keyof E, Set<(payload: unknown) => void>>();

  on<K extends keyof E>(event: K, fn: (payload: E[K]) => void): () => void {
    let set = this.map.get(event);
    if (!set) {
      set = new Set();
      this.map.set(event, set);
    }
    set.add(fn as (payload: unknown) => void);
    return () => set!.delete(fn as (payload: unknown) => void);
  }

  emit<K extends keyof E>(event: K, payload: E[K]): void {
    const set = this.map.get(event);
    if (!set) return;
    for (const fn of [...set]) {
      try {
        fn(payload);
      } catch (err) {
        console.error("[emitter] handler error", err);
      }
    }
  }
}
