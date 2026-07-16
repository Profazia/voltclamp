/* ============================================================================
 * VoltClamp — shared UI primitives barrel (FE_1 owns; FE_2 reuses these).
 * Render exclusively through these helpers — never innerHTML (M11).
 * ==========================================================================*/

export { h, clear, mount, replace, icon } from "./dom";
export type { Child, HProps } from "./dom";

export { Button } from "./button";
export type { ButtonOpts, ButtonVariant } from "./button";

export { Toggle } from "./toggle";
export type { ToggleOpts, ToggleHandle } from "./toggle";

export { Slider } from "./slider";
export type { SliderOpts, SliderHandle } from "./slider";

export { Select } from "./select";
export type { SelectOpts, SelectOption, SelectHandle } from "./select";

export { Card, Section, Field } from "./card";
export type { CardOpts, SectionOpts, FieldOpts } from "./card";

export { Stat, Banner, EmptyState, Spinner } from "./misc";
export type { StatOpts, StatHandle, Tone, BannerOpts, BannerTone, EmptyOpts } from "./misc";

export { openModal, confirmDialog } from "./modal";
export type { ModalHandle, OpenModalOpts, ConfirmOpts } from "./modal";
