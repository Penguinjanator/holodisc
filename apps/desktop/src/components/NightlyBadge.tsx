/// <reference types="vite/client" />
import { MoonStarsIcon } from "@phosphor-icons/react";

const isNightly = import.meta.env.MODE === "nightly";

export function NightlyBadge() {
  if (!isNightly) return null;
  return (
    <span className="nightly-channel" role="img" aria-label="Nightly — Experimental build" title="Nightly — Experimental build">
      <MoonStarsIcon aria-hidden="true" size={13} weight="fill" />
      <span>Nightly</span>
    </span>
  );
}
