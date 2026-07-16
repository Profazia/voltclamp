import { h, clear } from "./dom";
import { Button } from "./button";
import type { Child } from "./dom";

let root: HTMLElement | null = null;
function modalRoot(): HTMLElement {
  if (!root) {
    root = document.getElementById("vc-modal-root") as HTMLElement | null;
    if (!root) {
      root = h("div", { id: "vc-modal-root" });
      document.body.appendChild(root);
    }
  }
  return root;
}

const FOCUSABLE =
  'button, [href], input, select, textarea, [tabindex]:not([tabindex="-1"])';

export interface ModalHandle {
  close(): void;
}

export interface OpenModalOpts {
  title: string;
  body: Child;
  /** Footer nodes (buttons). If omitted, a Close button is added. */
  footer?: Child[];
  onClose?: () => void;
  /** Larger surface for denser content. */
  wide?: boolean;
}

/** Open a modal dialog. Traps focus, closes on Esc / scrim click / close btn. */
export function openModal(o: OpenModalOpts): ModalHandle {
  const host = modalRoot();
  const prevFocus = document.activeElement as HTMLElement | null;
  const titleId = `mtitle-${Math.random().toString(36).slice(2, 8)}`;

  let closed = false;
  const close = () => {
    if (closed) return;
    closed = true;
    document.removeEventListener("keydown", onKey, true);
    overlay.classList.remove("is-open");
    window.setTimeout(() => {
      if (overlay.parentNode) overlay.parentNode.removeChild(overlay);
    }, 180);
    o.onClose?.();
    prevFocus?.focus?.();
  };

  const closeBtn = h("button", {
    class: "vc-modal__close",
    attrs: { type: "button" },
    aria: { label: "Close dialog" },
    text: "✕",
    on: { click: close },
  });

  const footer = o.footer ?? [Button({ label: "Close", variant: "ghost", onClick: close })];

  const dialog = h(
    "div",
    {
      class: ["vc-modal", o.wide && "vc-modal--wide"],
      role: "dialog",
      attrs: { "aria-modal": "true", "aria-labelledby": titleId },
    },
    [
      h("div", { class: "vc-modal__header" }, [
        h("h2", { id: titleId, class: "vc-modal__title", text: o.title }),
        closeBtn,
      ]),
      h("div", { class: "vc-modal__body" }, [o.body]),
      h("div", { class: "vc-modal__footer" }, footer),
    ],
  );

  const overlay = h(
    "div",
    {
      class: "vc-overlay",
      on: {
        click: (e: Event) => {
          if (e.target === overlay) close();
        },
      },
    },
    [dialog],
  );

  const onKey = (e: KeyboardEvent) => {
    if (e.key === "Escape") {
      e.preventDefault();
      close();
      return;
    }
    if (e.key === "Tab") {
      const nodes = Array.from(dialog.querySelectorAll<HTMLElement>(FOCUSABLE)).filter(
        (n) => !n.hasAttribute("disabled"),
      );
      if (nodes.length === 0) return;
      const first = nodes[0];
      const last = nodes[nodes.length - 1];
      if (e.shiftKey && document.activeElement === first) {
        e.preventDefault();
        last.focus();
      } else if (!e.shiftKey && document.activeElement === last) {
        e.preventDefault();
        first.focus();
      }
    }
  };

  clear(host);
  host.appendChild(overlay);
  document.addEventListener("keydown", onKey, true);
  // Trigger enter transition on next frame.
  requestAnimationFrame(() => overlay.classList.add("is-open"));
  // Focus the first actionable control.
  requestAnimationFrame(() => {
    const target = dialog.querySelector<HTMLElement>(FOCUSABLE);
    target?.focus();
  });

  return { close };
}

export interface ConfirmOpts {
  title: string;
  body: string | Child;
  confirmLabel?: string;
  cancelLabel?: string;
  danger?: boolean;
}

/** Confirm dialog for destructive actions (M / UX confirmation-dialogs). */
export function confirmDialog(o: ConfirmOpts): Promise<boolean> {
  return new Promise((resolve) => {
    let handle: ModalHandle;
    const settle = (v: boolean) => {
      resolve(v);
      handle.close();
    };
    const body =
      typeof o.body === "string" ? h("p", { class: "vc-modal__text", text: o.body }) : o.body;

    handle = openModal({
      title: o.title,
      body,
      onClose: () => resolve(false),
      footer: [
        Button({
          label: o.cancelLabel ?? "Cancel",
          variant: "ghost",
          onClick: () => settle(false),
        }),
        Button({
          label: o.confirmLabel ?? "Confirm",
          variant: o.danger ? "danger" : "primary",
          onClick: () => settle(true),
        }),
      ],
    });
  });
}
