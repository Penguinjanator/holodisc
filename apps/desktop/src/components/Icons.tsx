import type { SVGProps } from "react";
import {
  ArrowClockwise,
  ArrowCounterClockwise,
  ArrowLineDown,
  ArrowCircleDown,
  ArrowLineUp,
  ArrowUUpLeft,
  ArrowUUpRight,
  ArrowUp,
  ArrowUpRight,
  ArrowsClockwise,
  ArrowsDownUp,
  ArrowsLeftRight,
  Asterisk,
  Camera,
  CaretDown,
  CaretLeft,
  CaretRight,
  CaretUp,
  Cat,
  ChatCircleText,
  Check,
  CheckCircle,
  Circle,
  Code,
  Coffee,
  Copy,
  Crosshair,
  CrosshairSimple,
  Cube,
  CubeTransparent,
  Diamond,
  Disc,
  DotsThree,
  DotsThreeCircle,
  DownloadSimple,
  Drop,
  Eject,
  Eye,
  EyeSlash,
  Eyeglasses,
  File,
  FilePdf,
  FilmStrip,
  Flame,
  Flashlight,
  FlipHorizontal,
  FlipVertical,
  Folder,
  FolderOpen,
  FolderPlus,
  GearSix,
  GridFour,
  Heart,
  Hexagon,
  House,
  Image as PhImage,
  Info,
  Key,
  Lightning,
  ListBullets,
  ListChecks,
  LockSimple,
  LockSimpleOpen,
  MagicWand,
  MagnifyingGlass,
  Moon,
  MusicNotes,
  Octagon,
  PaintBrush,
  Pause,
  Pentagon,
  Planet,
  Play,
  PlayCircle,
  PlugsConnected,
  Plus,
  PlusCircle,
  Printer,
  Pulse,
  Question,
  Seal,
  Shield,
  SidebarSimple,
  Sliders,
  Snowflake,
  Sparkle,
  SquaresFour,
  Stack,
  Star,
  Stop,
  Sun,
  SunHorizon,
  Target,
  TextAa,
  Trash,
  Tray,
  Triangle,
  VinylRecord,
  Warning,
  Waves,
  X,
} from "@phosphor-icons/react";

type IconProps = SVGProps<SVGSVGElement> & { size?: number };

const phProps = (size: number, p: Omit<IconProps, "size">) => ({
  size,
  weight: "regular" as const,
  "aria-hidden": true as const,
  ...p,
});

export function IconHome({ size = 15, ...p }: IconProps) {
  return <House {...phProps(size, p)} />;
}

export function IconSettings({ size = 15, ...p }: IconProps) {
  return <GearSix {...phProps(size, p)} />;
}

export function IconUndo({ size = 14, ...p }: IconProps) {
  return <ArrowUUpLeft {...phProps(size, p)} />;
}

export function IconRedo({ size = 14, ...p }: IconProps) {
  return <ArrowUUpRight {...phProps(size, p)} />;
}

export function IconRefresh({ size = 13, ...p }: IconProps) {
  return <ArrowClockwise {...phProps(size, p)} />;
}

export function IconCube({ size = 14, ...p }: IconProps) {
  return <Cube {...phProps(size, p)} />;
}

export function IconCubeTransparent({ size = 14, ...p }: IconProps) {
  return <CubeTransparent {...phProps(size, p)} />;
}

export function IconStar({ size = 14, ...p }: IconProps) {
  return <Star {...phProps(size, p)} />;
}

export function IconType({ size = 14, ...p }: IconProps) {
  return <TextAa {...phProps(size, p)} />;
}

export function IconImage({ size = 14, ...p }: IconProps) {
  return <PhImage {...phProps(size, p)} />;
}

export function IconMagicWand({ size = 14, ...p }: IconProps) {
  return <MagicWand {...phProps(size, p)} />;
}

export function IconImport({ size = 14, ...p }: IconProps) {
  return <DownloadSimple {...phProps(size, p)} />;
}

export function IconFolder({ size = 14, ...p }: IconProps) {
  return <Folder {...phProps(size, p)} />;
}

export function IconFolderOpen({ size = 14, ...p }: IconProps) {
  return <FolderOpen {...phProps(size, p)} />;
}

export function IconFolderPlus({ size = 15, ...p }: IconProps) {
  return <FolderPlus {...phProps(size, p)} />;
}

export function IconFile({ size = 14, ...p }: IconProps) {
  return <File {...phProps(size, p)} />;
}

export function IconFilePdf({ size = 14, ...p }: IconProps) {
  return <FilePdf {...phProps(size, p)} />;
}

export function IconPrinter({ size = 14, ...p }: IconProps) {
  return <Printer {...phProps(size, p)} weight="fill" />;
}

export function IconEye({ size = 14, ...p }: IconProps) {
  return <Eye {...phProps(size, p)} />;
}

export function IconEyeOff({ size = 14, ...p }: IconProps) {
  return <EyeSlash {...phProps(size, p)} />;
}

export function IconCopy({ size = 13, ...p }: IconProps) {
  return <Copy {...phProps(size, p)} />;
}

export function IconTrash({ size = 13, ...p }: IconProps) {
  return <Trash {...phProps(size, p)} />;
}

export function IconReset({ size = 12, ...p }: IconProps) {
  return <ArrowCounterClockwise {...phProps(size, p)} />;
}

export function IconHelp({ size = 13, ...p }: IconProps) {
  return <Question {...phProps(size, p)} />;
}

export function IconInfo({ size = 14, ...p }: IconProps) {
  return <Info {...phProps(size, p)} />;
}

export function IconKey({ size = 14, ...p }: IconProps) {
  return <Key {...phProps(size, p)} />;
}

export function IconPlug({ size = 14, ...p }: IconProps) {
  return <PlugsConnected {...phProps(size, p)} />;
}

export function IconPaintBrush({ size = 14, ...p }: IconProps) {
  return <PaintBrush {...phProps(size, p)} />;
}

export function IconFlame({ size = 14, ...p }: IconProps) {
  return <Flame {...phProps(size, p)} />;
}

export function IconDisc({ size = 15, ...p }: IconProps) {
  return <Disc {...phProps(size, p)} />;
}

export function IconVinylRecord({ size = 14, ...p }: IconProps) {
  return <VinylRecord {...phProps(size, p)} />;
}

export function IconPlay({ size = 13, ...p }: IconProps) {
  return <Play {...phProps(size, p)} weight="fill" />;
}

export function IconPlayCircle({ size = 14, ...p }: IconProps) {
  return <PlayCircle {...phProps(size, p)} weight="fill" />;
}

export function IconPause({ size = 13, ...p }: IconProps) {
  return <Pause {...phProps(size, p)} weight="fill" />;
}

export function IconStop({ size = 12, ...p }: IconProps) {
  return <Stop {...phProps(size, p)} weight="fill" />;
}

export function IconClose({ size = 15, ...p }: IconProps) {
  return <X {...phProps(size, p)} />;
}

export function IconChevronLeft({ size = 13, ...p }: IconProps) {
  return <CaretLeft {...phProps(size, p)} />;
}

export function IconChevronRight({ size = 13, ...p }: IconProps) {
  return <CaretRight {...phProps(size, p)} />;
}

export function IconChevronDown({ size = 12, ...p }: IconProps) {
  return <CaretDown {...phProps(size, p)} />;
}

export function IconChevronUp({ size = 12, ...p }: IconProps) {
  return <CaretUp {...phProps(size, p)} />;
}

export function IconSparkles({ size = 14, ...p }: IconProps) {
  return <Sparkle {...phProps(size, p)} />;
}

export function IconMoreHorizontal({ size = 14, ...p }: IconProps) {
  return <DotsThree {...phProps(size, p)} weight="bold" />;
}

export function IconMoreCircle({ size = 15, ...p }: IconProps) {
  return <DotsThreeCircle {...phProps(size, p)} />;
}

export function IconArrowUp({ size = 13, ...p }: IconProps) {
  return <ArrowUp {...phProps(size, p)} weight="bold" />;
}

export function IconPen({ size = 13, ...p }: IconProps) {
  return <PaintBrush {...phProps(size, p)} />;
}

export function IconFilm({ size = 13, ...p }: IconProps) {
  return <FilmStrip {...phProps(size, p)} />;
}

export function IconMusic({ size = 13, ...p }: IconProps) {
  return <MusicNotes {...phProps(size, p)} />;
}

export function IconSun({ size = 14, ...p }: IconProps) {
  return <Sun {...phProps(size, p)} />;
}

export function IconGrid({ size = 14, ...p }: IconProps) {
  return <GridFour {...phProps(size, p)} />;
}

export function IconGuides({ size = 14, ...p }: IconProps) {
  return <Target {...phProps(size, p)} />;
}

export function IconSnapDock({ size = 14, ...p }: IconProps) {
  return <CrosshairSimple {...phProps(size, p)} />;
}

/** Custom optical bowtie diffraction guide icon (no standard icon equivalent). */
export function IconBowtie({ size = 14, ...p }: IconProps) {
  return (
    <svg
      width={size}
      height={size}
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      strokeWidth={1.75}
      strokeLinecap="round"
      strokeLinejoin="round"
      aria-hidden={true}
      {...p}
    >
      <circle cx="12" cy="12" r="9" />
      <path d="M5.6 5.6 18.4 18.4M18.4 5.6 5.6 18.4" />
      <circle cx="12" cy="12" r="2.2" />
    </svg>
  );
}

export function IconSnap({ size = 13, ...p }: IconProps) {
  return <Crosshair {...phProps(size, p)} />;
}

export function IconMirror({ size = 13, ...p }: IconProps) {
  return <FlipHorizontal {...phProps(size, p)} />;
}

export function IconFlipVertical({ size = 13, ...p }: IconProps) {
  return <FlipVertical {...phProps(size, p)} />;
}

export function IconSymOff({ size = 15, ...p }: IconProps) {
  return <Circle {...phProps(size, p)} />;
}

export function IconSymLR({ size = 15, ...p }: IconProps) {
  return <FlipHorizontal {...phProps(size, p)} />;
}

export function IconSymTB({ size = 15, ...p }: IconProps) {
  return <FlipVertical {...phProps(size, p)} />;
}

export function IconSymQuad({ size = 15, ...p }: IconProps) {
  return <SquaresFour {...phProps(size, p)} />;
}

export function IconSymRadial({ size = 15, ...p }: IconProps) {
  return <SunHorizon {...phProps(size, p)} />;
}

export function IconSymKaleid({ size = 15, ...p }: IconProps) {
  return <Snowflake {...phProps(size, p)} />;
}

export function IconTray({ size = 14, ...p }: IconProps) {
  return <Tray {...phProps(size, p)} />;
}

export function IconEject({ size = 13, ...p }: IconProps) {
  return <Eject {...phProps(size, p)} weight="fill" />;
}

export function IconMessageSquare({ size = 14, ...p }: IconProps) {
  return <ChatCircleText {...phProps(size, p)} />;
}

export function IconArrowUpRight({ size = 12, ...p }: IconProps) {
  return <ArrowUpRight {...phProps(size, p)} />;
}

export function IconLock({ size = 13, ...p }: IconProps) {
  return <LockSimple {...phProps(size, p)} weight="fill" />;
}

export function IconUnlock({ size = 13, ...p }: IconProps) {
  return <LockSimpleOpen {...phProps(size, p)} />;
}

export function IconCamera({ size = 14, ...p }: IconProps) {
  return <Camera {...phProps(size, p)} />;
}

export function IconArrowsLeftRight({ size = 14, ...p }: IconProps) {
  return <ArrowsLeftRight {...phProps(size, p)} />;
}

export function IconArrowsDownUp({ size = 14, ...p }: IconProps) {
  return <ArrowsDownUp {...phProps(size, p)} />;
}

export function IconCoffee({ size = 14, ...p }: IconProps) {
  return <Coffee {...phProps(size, p)} weight="fill" />;
}

export function IconCheck({ size = 13, ...p }: IconProps) {
  return <Check {...phProps(size, p)} weight="bold" />;
}

export function IconCheckCircle({ size = 14, ...p }: IconProps) {
  return <CheckCircle {...phProps(size, p)} weight="fill" />;
}

export function IconWarning({ size = 14, ...p }: IconProps) {
  return <Warning {...phProps(size, p)} weight="fill" />;
}

export function IconList({ size = 14, ...p }: IconProps) {
  return <ListBullets {...phProps(size, p)} />;
}

export function IconListChecks({ size = 14, ...p }: IconProps) {
  return <ListChecks {...phProps(size, p)} />;
}

export function IconSearch({ size = 14, ...p }: IconProps) {
  return <MagnifyingGlass {...phProps(size, p)} />;
}

export function IconPlus({ size = 14, ...p }: IconProps) {
  return <Plus {...phProps(size, p)} weight="bold" />;
}

export function IconPlusCircle({ size = 14, ...p }: IconProps) {
  return <PlusCircle {...phProps(size, p)} weight="fill" />;
}

export function IconSidebarRight({ size = 15, ...p }: IconProps) {
  return <SidebarSimple {...phProps(size, p)} style={{ transform: "scaleX(-1)", ...p.style }} />;
}

export function IconSidebarLeft({ size = 15, ...p }: IconProps) {
  return <SidebarSimple {...phProps(size, p)} />;
}

export function IconLayers({ size = 15, ...p }: IconProps) {
  return <Stack {...phProps(size, p)} />;
}

export function IconEyeglasses({ size = 14, ...p }: IconProps) {
  return <Eyeglasses {...phProps(size, p)} />;
}

export function IconSliders({ size = 14, ...p }: IconProps) {
  return <Sliders {...phProps(size, p)} />;
}

export function IconBringForward({ size = 13, ...p }: IconProps) {
  return <ArrowLineUp {...phProps(size, p)} />;
}

export function IconDownload({ size = 14, ...p }: IconProps) {
  return <ArrowCircleDown {...phProps(size, p)} weight="fill" />;
}

export function IconSendBackward({ size = 13, ...p }: IconProps) {
  return <ArrowLineDown {...phProps(size, p)} />;
}

export function IconCode({ size = 14, ...p }: IconProps) {
  return <Code {...phProps(size, p)} />;
}

export function IconRotateClockwise({ size = 13, ...p }: IconProps) {
  return <ArrowsClockwise {...phProps(size, p)} />;
}

export function ShapeIcon({ shape, size = 13, ...p }: IconProps & { shape: string }) {
  switch (shape) {
    case "star":
      return <Star {...phProps(size, p)} />;
    case "crystal":
      return <Diamond {...phProps(size, p)} />;
    case "torus":
      return <Circle {...phProps(size, p)} />;
    case "heart":
      return <Heart {...phProps(size, p)} />;
    case "crescent":
      return <Moon {...phProps(size, p)} />;
    case "saturn":
      return <Planet {...phProps(size, p)} />;
    case "cubeCrystal":
      return <CubeTransparent {...phProps(size, p)} />;
    case "sealRing":
      return <Seal {...phProps(size, p)} />;
    case "lightningBolt":
      return <Lightning {...phProps(size, p)} />;
    case "tetrahedron":
      return <Triangle {...phProps(size, p)} />;
    case "cube":
      return <Cube {...phProps(size, p)} />;
    case "octahedron":
      return <Octagon {...phProps(size, p)} />;
    case "dodecahedron":
      return <Pentagon {...phProps(size, p)} />;
    case "icosahedron":
      return <Hexagon {...phProps(size, p)} />;
    default:
      return <Cube {...phProps(size, p)} />;
  }
}

export function TemplateIcon({ symbol, size = 14, ...p }: IconProps & { symbol: string }) {
  switch (symbol) {
    case "cat":
      return <Cat {...phProps(size, p)} />;
    case "shield":
      return <Shield {...phProps(size, p)} />;
    case "flame":
      return <Flame {...phProps(size, p)} />;
    case "koi":
      return <Drop {...phProps(size, p)} />;
    case "sparkles":
      return <Sparkle {...phProps(size, p)} />;
    case "merkaba":
      return <Asterisk {...phProps(size, p)} />;
    case "metatron":
      return <Hexagon {...phProps(size, p)} />;
    case "sun":
      return <Sun {...phProps(size, p)} />;
    case "rotate3d":
      return <ArrowsClockwise {...phProps(size, p)} />;
    default:
      return <Sparkle {...phProps(size, p)} />;
  }
}

export function MotionStyleIcon({ preset, size = 14, ...p }: IconProps & { preset: string }) {
  switch (preset) {
    case "spin":
      return <ArrowsClockwise {...phProps(size, p)} />;
    case "pulse":
      return <Pulse {...phProps(size, p)} />;
    case "orbit":
      return <Planet {...phProps(size, p)} />;
    case "wave":
      return <Waves {...phProps(size, p)} />;
    case "flip":
      return <FlipHorizontal {...phProps(size, p)} />;
    case "turn3D":
      return <CubeTransparent {...phProps(size, p)} />;
    default:
      return <FilmStrip {...phProps(size, p)} />;
  }
}

export function ViewingPresetIcon({ preset, size = 13, ...p }: IconProps & { preset: string }) {
  switch (preset) {
    case "benchDefault":
      return <Sun {...phProps(size, p)} />;
    case "bdWideStereo":
      return <Eyeglasses {...phProps(size, p)} />;
    case "bdTurntable360":
      return <VinylRecord {...phProps(size, p)} />;
    case "bdNearAxis360":
      return <Flashlight {...phProps(size, p)} />;
    case "dvdStereo":
      return <Disc {...phProps(size, p)} />;
    default:
      return <Eyeglasses {...phProps(size, p)} />;
  }
}
