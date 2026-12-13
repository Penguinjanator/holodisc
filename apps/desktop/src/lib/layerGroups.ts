import type { StudioLayer } from "./studioTypes";

type GroupFields = Pick<StudioLayer, "groupId" | "groupRepeatCount" | "groupSpacing">;

export function groupFields(layer: GroupFields): GroupFields {
  if (!layer.groupId) return {};
  const { groupId, groupRepeatCount = 1, groupSpacing = 1 } = layer;
  return {
    groupId: groupId.toUpperCase(),
    groupRepeatCount: Number.isFinite(groupRepeatCount) ? Math.min(16, Math.max(1, Math.round(groupRepeatCount))) : 1,
    groupSpacing: Number.isFinite(groupSpacing) ? Math.min(1, Math.max(0.15, groupSpacing)) : 1,
  };
}

export function groupEligible(layer: StudioLayer): boolean {
  return !layer.groupId && (layer.fillMode === "ring" || layer.kind === "curvedText3D");
}

export function canGroup(layers: StudioLayer[]): boolean {
  return layers.length > 1 && layers.every(groupEligible);
}

export function withoutGroup(layer: StudioLayer): StudioLayer {
  const { groupId, groupRepeatCount, groupSpacing, ...member } = layer;
  return member;
}

export function setGroup(layers: StudioLayer[], ids: Set<string>, group?: GroupFields): StudioLayer[] {
  return layers.map(layer => !ids.has(layer.id) ? layer :
    group?.groupId ? { ...layer, ...groupFields(group) } : withoutGroup(layer));
}

// Keep one set of controls for all members, including hidden ones. Deleting a
// group's penultimate layer releases its last member without changing its own symmetry.
export function normalizeGroups(layers: StudioLayer[]): StudioLayer[] {
  const groups = new Map<string, { first: StudioLayer; size: number }>();
  for (const layer of layers) {
    if (!layer.groupId || (layer.fillMode === "cover" && layer.kind !== "curvedText3D")) continue;
    const entry = groups.get(layer.groupId);
    if (entry) entry.size++;
    else groups.set(layer.groupId, { first: layer, size: 1 });
  }
  return layers.map(layer => {
    if (!layer.groupId) return layer;
    const group = groups.get(layer.groupId);
    if (!group || group.size < 2 || (layer.fillMode === "cover" && layer.kind !== "curvedText3D")) return withoutGroup(layer);
    return { ...layer, ...groupFields(group.first) };
  });
}

// A complete array gets its own ID. Partial copies are independent layers.
export function duplicateMembers(layers: StudioLayer[], ids: Set<string>, newId: () => string): StudioLayer[] {
  const partial = new Set(layers.filter(l => !ids.has(l.id)).map(l => l.groupId));
  const groups = new Map<string, string>();
  return layers.filter(l => ids.has(l.id)).map(layer => {
    const copy = {
      ...withoutGroup(layer),
      id: newId(),
      name: `${layer.name} Copy`,
      angleDeg: (layer.angleDeg + 30) % 360,
      text: layer.text ? { ...layer.text } : undefined,
    };
    if (!layer.groupId || partial.has(layer.groupId)) return copy;
    const groupId = groups.get(layer.groupId) ?? newId();
    groups.set(layer.groupId, groupId);
    return { ...copy, ...groupFields(layer), groupId };
  });
}
