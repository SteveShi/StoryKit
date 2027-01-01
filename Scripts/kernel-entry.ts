// Headless Cartographer Kernel entry for Apple JavaScriptCore (ZeroKit native macOS host).
// Never modifies the upstream web/cartographer submodule.

const g = globalThis as Record<string, any>

// 1. Minimal headless shims for bare JavaScriptCore (JSContext)
if (typeof g.performance === 'undefined') {
  const t0 = Date.now()
  g.performance = {
    now: () => (typeof g.__storykitNowMs === 'function' ? g.__storykitNowMs() : Date.now() - t0),
  }
}

if (typeof g.ImageData === 'undefined') {
  g.ImageData = class ImageData {
    width: number
    height: number
    data: Uint8ClampedArray
    constructor(w: number, h: number) {
      this.width = w
      this.height = h
      this.data = new Uint8ClampedArray(w * h * 4)
    }
  }
}

if (typeof g.Path2D === 'undefined') {
  g.Path2D = class Path2D {
    d: string
    constructor(arg?: string | { d?: string }) {
      this.d = typeof arg === 'string' ? arg : (arg?.d ?? '')
    }
  }
}

if (typeof g.DOMMatrix === 'undefined') {
  g.DOMMatrix = class DOMMatrix {
    a = 1
    b = 0
    c = 0
    d = 1
    e = 0
    f = 0
    constructor(init?: number[]) {
      if (Array.isArray(init) && init.length >= 6) {
        this.a = init[0]
        this.b = init[1]
        this.c = init[2]
        this.d = init[3]
        this.e = init[4]
        this.f = init[5]
      }
    }
    inverse() {
      const det = this.a * this.d - this.b * this.c
      if (!Number.isFinite(det) || Math.abs(det) < 1e-12) return new g.DOMMatrix()
      const inv = 1 / det
      return new g.DOMMatrix([
        this.d * inv,
        -this.b * inv,
        -this.c * inv,
        this.a * inv,
        (this.c * this.f - this.d * this.e) * inv,
        (this.b * this.e - this.a * this.f) * inv,
      ])
    }
    scale(sx = 1, sy = sx) {
      return new g.DOMMatrix([this.a * sx, this.b * sx, this.c * sy, this.d * sy, this.e, this.f])
    }
  }
}

if (typeof g.TextDecoder === 'undefined') {
  g.TextDecoder = class TextDecoder {
    decode(input?: ArrayBuffer | ArrayBufferView): string {
      if (!input) return ''
      const u8 = input instanceof Uint8Array ? input : ArrayBuffer.isView(input) ? new Uint8Array(input.buffer, input.byteOffset, input.byteLength) : new Uint8Array(input)
      if (typeof g.__storykitDecodeUTF8 === 'function') {
        return String(g.__storykitDecodeUTF8(u8))
      }
      // Pure JS UTF-8 fallback
      let out = ''
      let i = 0
      while (i < u8.length) {
        const c = u8[i++]
        if (c < 0x80) out += String.fromCharCode(c)
        else if ((c & 0xe0) === 0xc0) out += String.fromCharCode(((c & 0x1f) << 6) | (u8[i++] & 0x3f))
        else if ((c & 0xf0) === 0xe0) out += String.fromCharCode(((c & 0x0f) << 12) | ((u8[i++] & 0x3f) << 6) | (u8[i++] & 0x3f))
        else {
          const cp = (((c & 0x07) << 18) | ((u8[i++] & 0x3f) << 12) | ((u8[i++] & 0x3f) << 6) | (u8[i++] & 0x3f)) - 0x10000
          out += String.fromCharCode(0xd800 + (cp >> 10), 0xdc00 + (cp & 0x3ff))
        }
      }
      return out
    }
  }
}

if (typeof g.atob === 'undefined') {
  const B64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
  g.atob = (input: string): string => {
    const s = String(input).replace(/[\t\n\f\r ]+/g, '').replace(/=+$/, '')
    let out = ''
    for (let i = 0; i < s.length; ) {
      const a = B64.indexOf(s[i++])
      const b = B64.indexOf(s[i++])
      const c = i < s.length ? B64.indexOf(s[i++]) : -1
      const d = i < s.length ? B64.indexOf(s[i++]) : -1
      const n = (a << 18) | (b << 12) | ((c < 0 ? 0 : c) << 6) | (d < 0 ? 0 : d)
      out += String.fromCharCode((n >> 16) & 255)
      if (c >= 0) out += String.fromCharCode((n >> 8) & 255)
      if (d >= 0) out += String.fromCharCode(n & 255)
    }
    return out
  }
}

if (typeof g.Blob === 'undefined') {
  g.Blob = class Blob {
    private _bytes: Uint8Array
    constructor(parts: any[] = []) {
      const chunks: Uint8Array[] = parts.map((p) => {
        if (p instanceof Uint8Array) return p
        if (ArrayBuffer.isView(p)) return new Uint8Array(p.buffer, p.byteOffset, p.byteLength)
        if (p instanceof ArrayBuffer) return new Uint8Array(p)
        return new Uint8Array(0)
      })
      const total = chunks.reduce((acc, c) => acc + c.byteLength, 0)
      const merged = new Uint8Array(total)
      let off = 0
      for (const c of chunks) { merged.set(c, off); off += c.byteLength }
      this._bytes = merged
    }
    stream() {
      const bytes = this._bytes
      return {
        pipeThrough(ds: any) {
          if (ds?.format === 'gzip' && typeof g.__storykitGunzip === 'function') {
            const out: Uint8Array | null = g.__storykitGunzip(bytes)
            if (out) return out.buffer.slice(out.byteOffset, out.byteOffset + out.byteLength)
          }
          return bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength)
        },
      }
    }
  }
}

// Native gzipped public asset shim for real.ts (`fetch` + `Response` + `DecompressionStream`)
// Swift's `__storykitLoadPublicGz(path)` reads and gunzips directly from StoryKit.app/Contents/Resources/.
if (typeof g.DecompressionStream === 'undefined') {
  g.DecompressionStream = class DecompressionStream {
    constructor(public format: string) {}
  }
}
if (typeof g.Response === 'undefined') {
  g.Response = class Response {
    private _buf: ArrayBuffer
    ok = true
    status = 200
    body: { pipeThrough: (s: any) => any }
    constructor(buf: ArrayBuffer) {
      this._buf = buf
      this.body = { pipeThrough: () => buf }
    }
    async blob() { return this._buf }
    async arrayBuffer() { return this._buf }
  }
}
if (typeof g.fetch === 'undefined') {
  g.fetch = async (url: string) => {
    const clean = String(url).replace(/^\.\//, '')
    if (typeof g.__storykitLoadPublicGz !== 'function') {
      throw new Error(`Native asset loader unavailable for ${clean}`)
    }
    const u8: Uint8Array | null = g.__storykitLoadPublicGz(clean)
    if (!u8 || !u8.byteLength) {
      return { ok: false, status: 404, async blob() { return new ArrayBuffer(0) } }
    }
    const ab = u8.buffer.slice(u8.byteOffset, u8.byteOffset + u8.byteLength)
    return new g.Response(ab)
  }
}

function parseFontPx(font: string): number {
  const m = /(\d+(?:\.\d+)?)px/.exec(font)
  return m ? parseFloat(m[1]) : 14
}

function fallbackMeasureWidth(font: string, text: string): number {
  const px = parseFontPx(font)
  let w = 0
  for (let i = 0; i < text.length; i++) {
    const code = text.charCodeAt(i)
    if (code >= 0x2e80 && code <= 0x9fff) w += px * 0.98
    else if (code >= 0xff00 && code <= 0xffef) w += px * 0.98
    else if (code >= 0x3000 && code <= 0x30ff) w += px * 0.95
    else if (code === 32) w += px * 0.30
    else if (code >= 65 && code <= 90) w += px * 0.66
    else w += px * 0.54
  }
  return w
}

function makeHeadlessCanvas(width = 1, height = 1) {
  let _w = width
  let _h = height
  let _font = '14px sans-serif'
  const ctx2d: Record<string, any> = {
    get font() { return _font },
    set font(v: string) { _font = String(v || '14px sans-serif') },
    createImageData(w: number, h: number) { return new g.ImageData(w, h) },
    putImageData() {},
    measureText(text: string) {
      const s = String(text ?? '')
      const w =
        typeof g.__storykitMeasureText === 'function'
          ? Number(g.__storykitMeasureText(_font, s))
          : fallbackMeasureWidth(_font, s)
      const px = parseFontPx(_font)
      return {
        width: Number.isFinite(w) ? w : fallbackMeasureWidth(_font, s),
        actualBoundingBoxAscent: px * 0.8,
        actualBoundingBoxDescent: px * 0.2,
      }
    },
    save() {}, restore() {}, fillRect() {}, clearRect() {},
    beginPath() {}, closePath() {}, moveTo() {}, lineTo() {}, stroke() {}, fill() {},
  }
  return {
    get width() { return _w },
    set width(v: number) { _w = v },
    get height() { return _h },
    set height(v: number) { _h = v },
    getContext() { return ctx2d },
    toDataURL() { return 'data:image/png;base64,' },
  }
}

if (typeof g.document === 'undefined') {
  g.document = {
    documentElement: { lang: 'zh-CN' },
    createElement(tag: string) {
      if (tag === 'canvas') return makeHeadlessCanvas(1, 1)
      return {}
    },
  }
}

// 2. Import pure Cartographer modules (zero Three.js / Vue / DOM dependencies)
import { boot, eager, resolveEnabled, activePlugins, requiredPlugins } from '../web/cartographer/src/kernel'
import { PLUGINS } from '../web/cartographer/src/packs/manifest'
import { WORLD } from '../web/cartographer/src/packs/world'
import { SETTLEMENT } from '../web/cartographer/src/packs/settlement'
import { TOWN3D } from '../web/cartographer/src/packs/town3d'
import { ATLAS_STYLES } from '../web/cartographer/src/packs/cartography/paper/styles'
import {
  AtlasStyles,
  atlasStyles,
  themeById,
  FONT_PRESETS,
  setFontPreset,
  type AtlasOpts,
  type StyleId,
} from '../web/cartographer/src/render/atlas/styles'
import { generateWorld, type WorldCache } from '../web/cartographer/src/gen/world'
import { loadEarth } from '../web/cartographer/src/gen/earth'
import { loadEarthGrid, loadEarthFeatures, type EarthRes } from '../web/cartographer/src/gen/earth/real'
import {
  DEFAULT_PARAMS,
  normalizeParams,
  BIOME_NAMES,
  isSettlement,
  type World,
  type WorldEdits,
  type WorldParams,
  type Label,
  type Area,
} from '../web/cartographer/src/gen/types'
import { inferAreas, type AreaKind } from '../web/cartographer/src/gen/areas'
import { paintLand, sketchFromWorld, bumpSketch, RANGE_DEFAULT } from '../web/cartographer/src/gen/sketch'
import { latitudeOf } from '../web/cartographer/src/gen/climate'
import { polities, realmPolity } from '../web/cartographer/src/gen/polity'
import { namingChoices } from '../web/cartographer/src/gen/naming'
import { settings, settingOf } from '../web/cartographer/src/gen/setting'
import { autoContinents, floodLand } from '../web/cartographer/src/editor/layers'
import { smoothRivers, type SmoothRiver } from '../web/cartographer/src/render/rivers'
import { marginOf } from '../web/cartographer/src/render/atlas/index'
import { LABEL_SHRINK, MIN_LABEL_PX } from '../web/cartographer/src/render/atlas/labelSize'
import { buildAtlasChrome } from '../web/cartographer/src/render/atlas/svg/chrome'
import { chromeFit } from '../web/cartographer/src/render/atlas/svg/inset'
import { buildAtlasVector } from '../web/cartographer/src/render/atlas/svg/vector'
import type { DisplayList, PathItem, TextItem } from '../web/cartographer/src/render/atlas/svg/displayList'
import { fromWorld } from '../web/cartographer/src/settlement/fromWorld'
import { generateSettlement, generateHistory } from '../web/cartographer/src/settlement/generate'
import { snapshot, type SettlementHistory } from '../web/cartographer/src/settlement/history'
import { DEFAULT_SETTLEMENT, type Settlement, type SettlementParams } from '../web/cartographer/src/settlement/types'
import { GROUPS, FUNCTIONS, FEATURES, featureEnv, resolveCounts } from '../web/cartographer/src/settlement/features'
import { MOTIF_INFO } from '../web/cartographer/src/settlement/tensor'
import { cultures, planChoices } from '../web/cartographer/src/settlement/culture'
import { settleThemes } from '../web/cartographer/src/settlement/themes'
import { describeAt } from '../web/cartographer/src/settlement/describe'
import { peopleStats } from '../web/cartographer/src/settlement/people'
import { LAND_USES, landUseStats, landUseColor } from '../web/cartographer/src/settlement/landuse'
import { defaultRegions, type SettleRegion } from '../web/cartographer/src/settlement/regions'
import { buildSettlementVector, buildGroundVector, buildSettlementChrome } from '../web/cartographer/src/render/settlementMap'
import { buildTown } from '../web/cartographer/src/render/town3d/massing'
import { townKits } from '../web/cartographer/src/render/town3d/kits'
import { physicalTexturePixels } from '../web/cartographer/src/render/texturePixels'
import { shoreRelief } from '../web/cartographer/src/render/aerial/lakeShore'
import { buildMaterialMask, buildDetailMask } from '../web/cartographer/src/render/aerial/mask'
import { holoFields } from '../web/cartographer/src/render/holo/fields'
import { HOLO_PALETTES } from '../web/cartographer/src/render/holo/palettes'
import { GROW_VERSION, lotAtPoint, ROAD_WIDTH, WAY_ID, checkState } from '../web/cartographer/src/settlement/grow/core'
import { addRoad, removeRoad } from '../web/cartographer/src/settlement/grow/plan'
import { paintTerrain, placeAt, removeLot } from '../web/cartographer/src/settlement/grow/manual'
import { seedNatural } from '../web/cartographer/src/settlement/grow/natural'
import { advance, newDriver, type GrowDriver } from '../web/cartographer/src/settlement/grow/demands'
import { toSettlement } from '../web/cartographer/src/settlement/grow/draw'
import { segDist } from '../web/cartographer/src/settlement/geom'
import type { GrowParams, GrowState, GrowRoadKind, GrowBrush } from '../web/cartographer/src/settlement/grow/api'
import { setLang, lang as getCurrentLang, t, worldTitle, settlementTitle, placeName, type Lang } from '../web/cartographer/src/i18n'

// 3. Compact Binary DisplayList Encoder (zero JSON / zero Objective-C NSDictionary churn)
// Opcodes:
//   1 = DEFINE_CLIP: u32 idIdx, u32 dIdx, u8 evenOdd, i32 withinIdx, u8 hasMat, [6*f32]
//   2 = BEGIN_SEGMENT: u8 space (0=page, 1=map), u8 furniture
//   3 = DRAW_PATH: u32 dIdx, f32 opacity, u8 flags (1=fill,2=evenOdd,4=stroke,8=mat),
//                  u32 fillRGBA, u32 strokeRGBA, f32 strokeW, u8 cap, u8 join, i32 clipIdx,
//                  u8 dashCount, [dashCount*f32], [6*f32 if mat]
//   4 = DRAW_TEXT: u32 textIdx, u32 fontIdx, f32 x, f32 y, f32 opacity, u8 align, u8 baseline,
//                  u8 flags (1=fill,2=stroke,4=mat), u32 fillRGBA, u32 strokeRGBA, f32 strokeW, [6*f32 if mat]

function packCSSColor(raw: string | undefined, alphaMul: number): number {
  if (!raw) return 0
  const s = raw.trim().toLowerCase()
  if (!s || s === 'none' || s === 'transparent') return 0
  let r = 0, gr = 0, b = 0, a = 1
  if (s.charCodeAt(0) === 35) {
    const hex = s.slice(1)
    if (hex.length === 3) {
      r = parseInt(hex[0] + hex[0], 16)
      gr = parseInt(hex[1] + hex[1], 16)
      b = parseInt(hex[2] + hex[2], 16)
    } else if (hex.length === 6) {
      const v = parseInt(hex, 16)
      r = (v >> 16) & 255
      gr = (v >> 8) & 255
      b = v & 255
    } else if (hex.length === 8) {
      const v = parseInt(hex, 16)
      r = (v >>> 24) & 255
      gr = (v >>> 16) & 255
      b = (v >>> 8) & 255
      a = (v & 255) / 255
    }
  } else if (s.startsWith('rgb')) {
    const l = s.indexOf('(')
    const rp = s.lastIndexOf(')')
    if (l >= 0 && rp > l) {
      const p = s.slice(l + 1, rp).split(',')
      r = Math.max(0, Math.min(255, Math.round(parseFloat(p[0] || '0'))))
      gr = Math.max(0, Math.min(255, Math.round(parseFloat(p[1] || '0'))))
      b = Math.max(0, Math.min(255, Math.round(parseFloat(p[2] || '0'))))
      if (p.length >= 4) a = parseFloat(p[3])
    }
  } else if (s === 'white') {
    r = gr = b = 255
  }
  const aa = Math.max(0, Math.min(255, Math.round(a * alphaMul * 255)))
  return (((r & 255) << 24) | ((gr & 255) << 16) | ((b & 255) << 8) | (aa & 255)) >>> 0
}

class BinaryWriter {
  buf: Uint8Array
  dv: DataView
  pos = 0
  constructor(initial = 131072) {
    this.buf = new Uint8Array(initial)
    this.dv = new DataView(this.buf.buffer)
  }
  ensure(extra: number) {
    if (this.pos + extra <= this.buf.length) return
    let next = this.buf.length * 2
    while (next < this.pos + extra) next *= 2
    const nbuf = new Uint8Array(next)
    nbuf.set(this.buf.subarray(0, this.pos))
    this.buf = nbuf
    this.dv = new DataView(this.buf.buffer)
  }
  u8(v: number) { this.ensure(1); this.buf[this.pos++] = v & 255 }
  u32(v: number) { this.ensure(4); this.dv.setUint32(this.pos, v >>> 0, true); this.pos += 4 }
  i32(v: number) { this.ensure(4); this.dv.setInt32(this.pos, v | 0, true); this.pos += 4 }
  f32(v: number) { this.ensure(4); this.dv.setFloat32(this.pos, Number.isFinite(v) ? v : 0, true); this.pos += 4 }
  finish(): Uint8Array { return this.buf.subarray(0, this.pos) }
}

function encodeDisplayListBinary(
  dl: DisplayList,
  paperRGB: [number, number, number],
  elapsedMs: number,
  includeFurniture = true,
  viewerMode = false,
  chromeRimPt = 0,
): string {
  const strings: string[] = []
  const strMap = new Map<string, number>()
  const intern = (s: string, dedup = false): number => {
    if (dedup) {
      const ex = strMap.get(s)
      if (ex !== undefined) return ex
      const idx = strings.length
      strings.push(s)
      strMap.set(s, idx)
      return idx
    }
    const idx = strings.length
    strings.push(s)
    return idx
  }

  const clipIds = new Map<string, number>()
  let clipOrder = 0
  for (const id of dl.clips.keys()) clipIds.set(id, clipOrder++)

  const w = new BinaryWriter(131072)

  // Emit clips first
  for (const [id, c] of dl.clips.entries()) {
    w.u8(1)
    w.u32(clipIds.get(id)!)
    w.u32(intern(c.d, false))
    w.u8(c.rule === 'evenodd' ? 1 : 0)
    w.i32(c.within && clipIds.has(c.within) ? clipIds.get(c.within)! : -1)
    const hasM = !!(c.m && c.m.length === 6)
    w.u8(hasM ? 1 : 0)
    if (hasM) for (let k = 0; k < 6; k++) w.f32(c.m![k])
  }

  const capCode = (c?: string) => (c === 'round' ? 1 : c === 'square' ? 2 : 0)
  const joinCode = (j?: string) => (j === 'round' ? 1 : j === 'bevel' ? 2 : 0)
  const alignCode = (a: string) => (a === 'middle' ? 1 : a === 'end' ? 2 : 0)
  const baseCode = (b: string) => (b === 'central' ? 1 : b === 'hanging' ? 2 : b === 'text-after-edge' ? 3 : 0)

  for (const seg of dl.segments) {
    if (viewerMode) {
      if (seg.space !== 'map' || seg.furniture) continue
    } else if (!includeFurniture && seg.furniture) {
      continue
    }
    w.u8(2)
    w.u8(seg.space === 'map' ? 1 : 0)
    w.u8(seg.furniture ? 1 : 0)

    for (const it of seg.items) {
      if (viewerMode && (it.k === 'text' || (it as any).g)) continue
      if (it.k === 'path') {
        const p = it as PathItem
        if (p.opacity <= 0.002) continue
        const hasFill = !!(p.fill?.color && p.fill.alpha > 0.001)
        const hasStroke = !!(p.stroke?.color && p.stroke.alpha > 0.001 && p.stroke.width > 0.001)
        if (!hasFill && !hasStroke) continue
        const hasMat = !!(p.m && p.m.length === 6)
        const flags = (hasFill ? 1 : 0) | (p.fill?.rule === 'evenodd' ? 2 : 0) | (hasStroke ? 4 : 0) | (hasMat ? 8 : 0)
        w.u8(3)
        w.u32(intern(p.d, false))
        w.f32(p.opacity)
        w.u8(flags)
        w.u32(hasFill ? packCSSColor(p.fill!.color, p.fill!.alpha) : 0)
        w.u32(hasStroke ? packCSSColor(p.stroke!.color, p.stroke!.alpha) : 0)
        w.f32(hasStroke ? p.stroke!.width : 0)
        w.u8(capCode(p.stroke?.cap))
        w.u8(joinCode(p.stroke?.join))
        w.i32(p.clip && clipIds.has(p.clip) ? clipIds.get(p.clip)! : -1)
        const dash = p.stroke?.dash
        const dLen = dash ? Math.min(16, dash.length) : 0
        w.u8(dLen)
        for (let k = 0; k < dLen; k++) w.f32(dash![k])
        if (hasMat) for (let k = 0; k < 6; k++) w.f32(p.m![k])
      } else {
        const tx = it as TextItem
        if (tx.optional?.zoom || tx.opacity <= 0.002 || !tx.t) continue
        const hasFill = !!(tx.fill?.color && tx.fill.alpha > 0.005)
        const hasStroke = !!(tx.stroke?.color && tx.stroke.alpha > 0.005 && tx.stroke.width > 0.05)
        if (!hasFill && !hasStroke) continue
        const hasMat = !!(tx.m && tx.m.length === 6)
        const flags = (hasFill ? 1 : 0) | (hasStroke ? 2 : 0) | (hasMat ? 4 : 0)
        w.u8(4)
        w.u32(intern(tx.t, false))
        w.u32(intern(tx.font, true))
        w.f32(tx.x)
        w.f32(tx.y)
        w.f32(tx.opacity)
        w.u8(alignCode(tx.align))
        w.u8(baseCode(tx.baseline))
        w.u8(flags)
        w.u32(hasFill ? packCSSColor(tx.fill!.color, tx.fill!.alpha) : 0)
        w.u32(hasStroke ? packCSSColor(tx.stroke!.color, tx.stroke!.alpha) : 0)
        w.f32(hasStroke ? tx.stroke!.width : 0)
        if (hasMat) for (let k = 0; k < 6; k++) w.f32(tx.m![k])
      }
    }
  }

  g.__storykitBinaryOps = w.finish()
  g.__storykitBinaryStrings = strings

  return JSON.stringify({
    elapsedMs,
    width: dl.width,
    height: dl.height,
    M: dl.M,
    MW: dl.MW,
    MH: dl.MH,
    paper: paperRGB,
    clipCount: clipOrder,
    opsBytes: w.pos,
    stringCount: strings.length,
    labelK: dl.labelK,
    chromeRimPt,
  })
}

// Direct Canvas2D -> compact binary opcode proxy so unmodified DisplayList.render(),
// DisplayList.renderLabels(), buildAtlasChrome(), and buildSettlementChrome() stream directly to Swift CoreGraphics.
// Additional opcodes:
//   5 = SAVE
//   6 = RESTORE
//   7 = SET_TRANSFORM: 6*f32
//   8 = CLIP_PATH: u32 dIdx, u8 evenOdd
//   9 = CLIP_RECT: 4*f32 (x, y, w, h)
//  10 = CONCAT_TRANSFORM: 6*f32
class BinaryCanvas2D {
  canvas: { width: number; height: number; clientWidth: number; clientHeight: number }
  globalAlpha = 1
  fillStyle: any = '#000000'
  strokeStyle: any = '#000000'
  lineWidth = 1
  lineCap = 'butt'
  lineJoin = 'miter'
  font = '14px sans-serif'
  textAlign = 'left'
  textBaseline = 'alphabetic'
  private lineDash: number[] = []
  private pendingRect: [number, number, number, number] | null = null
  private stack: {
    globalAlpha: number
    fillStyle: any
    strokeStyle: any
    lineWidth: number
    lineCap: string
    lineJoin: string
    font: string
    textAlign: string
    textBaseline: string
    lineDash: number[]
  }[] = []
  w = new BinaryWriter(65536)
  strings: string[] = []
  private strMap = new Map<string, number>()
  skipFills: boolean

  constructor(pxW: number, pxH: number, cssW: number, cssH: number, skipFills = false) {
    this.canvas = { width: pxW, height: pxH, clientWidth: cssW, clientHeight: cssH }
    this.skipFills = skipFills
  }

  private intern(s: string, dedup = false): number {
    if (dedup) {
      const ex = this.strMap.get(s)
      if (ex !== undefined) return ex
      const idx = this.strings.length
      this.strings.push(s)
      this.strMap.set(s, idx)
      return idx
    }
    const idx = this.strings.length
    this.strings.push(s)
    return idx
  }

  save() {
    this.stack.push({
      globalAlpha: this.globalAlpha,
      fillStyle: this.fillStyle,
      strokeStyle: this.strokeStyle,
      lineWidth: this.lineWidth,
      lineCap: this.lineCap,
      lineJoin: this.lineJoin,
      font: this.font,
      textAlign: this.textAlign,
      textBaseline: this.textBaseline,
      lineDash: this.lineDash.slice(),
    })
    this.w.u8(5)
  }

  restore() {
    const prev = this.stack.pop()
    if (prev) {
      this.globalAlpha = prev.globalAlpha
      this.fillStyle = prev.fillStyle
      this.strokeStyle = prev.strokeStyle
      this.lineWidth = prev.lineWidth
      this.lineCap = prev.lineCap
      this.lineJoin = prev.lineJoin
      this.font = prev.font
      this.textAlign = prev.textAlign
      this.textBaseline = prev.textBaseline
      this.lineDash = prev.lineDash
    }
    this.w.u8(6)
  }

  setTransform(a: number, b: number, c: number, d: number, e: number, f: number) {
    this.w.u8(7)
    this.w.f32(a); this.w.f32(b); this.w.f32(c); this.w.f32(d); this.w.f32(e); this.w.f32(f)
  }

  transform(a: number, b: number, c: number, d: number, e: number, f: number) {
    this.w.u8(10)
    this.w.f32(a); this.w.f32(b); this.w.f32(c); this.w.f32(d); this.w.f32(e); this.w.f32(f)
  }

  translate(x: number, y: number) {
    if (x === 0 && y === 0) return
    this.transform(1, 0, 0, 1, x, y)
  }

  scale(sx: number, sy: number) {
    if (sx === 1 && sy === 1) return
    this.transform(sx, 0, 0, sy, 0, 0)
  }

  rotate(rad: number) {
    if (rad === 0) return
    const c = Math.cos(rad)
    const s = Math.sin(rad)
    this.transform(c, s, -s, c, 0, 0)
  }

  setLineDash(dash: number[]) {
    this.lineDash = Array.isArray(dash) ? dash.slice(0, 16) : []
  }

  beginPath() {
    this.pendingRect = null
  }

  rect(x: number, y: number, w: number, h: number) {
    this.pendingRect = [x, y, w, h]
  }

  clip(pathOrRule?: any, rule?: string) {
    if (pathOrRule && typeof pathOrRule === 'object' && typeof pathOrRule.d === 'string') {
      if (!pathOrRule.d) return
      this.w.u8(8)
      this.w.u32(this.intern(pathOrRule.d, false))
      this.w.u8(rule === 'evenodd' ? 1 : 0)
    } else if (this.pendingRect) {
      const [x, y, rw, rh] = this.pendingRect
      this.pendingRect = null
      this.w.u8(9)
      this.w.f32(x); this.w.f32(y); this.w.f32(rw); this.w.f32(rh)
    }
  }

  fill(p2d?: any, rule?: string) {
    if (this.skipFills || this.globalAlpha <= 0.002) return
    if (typeof this.fillStyle !== 'string') return
    const d = p2d && typeof p2d.d === 'string' ? p2d.d : ''
    if (!d) return
    const rgba = packCSSColor(this.fillStyle, 1.0)
    if ((rgba & 255) === 0) return
    this.w.u8(3)
    this.w.u32(this.intern(d, false))
    this.w.f32(this.globalAlpha)
    this.w.u8(1 | (rule === 'evenodd' ? 2 : 0))
    this.w.u32(rgba)
    this.w.u32(0)
    this.w.f32(0)
    this.w.u8(0)
    this.w.u8(0)
    this.w.i32(-1)
    this.w.u8(0)
  }

  fillRect(x: number, y: number, rw: number, rh: number) {
    if (this.skipFills || this.globalAlpha <= 0.002) return
    if (typeof this.fillStyle !== 'string') return
    const rgba = packCSSColor(this.fillStyle, 1.0)
    if ((rgba & 255) === 0) return
    const d = `M${x} ${y}H${x + rw}V${y + rh}H${x}Z`
    this.w.u8(3)
    this.w.u32(this.intern(d, false))
    this.w.f32(this.globalAlpha)
    this.w.u8(1)
    this.w.u32(rgba)
    this.w.u32(0)
    this.w.f32(0)
    this.w.u8(0)
    this.w.u8(0)
    this.w.i32(-1)
    this.w.u8(0)
  }

  stroke(p2d?: any) {
    if (this.globalAlpha <= 0.002 || this.lineWidth <= 0.001) return
    if (typeof this.strokeStyle !== 'string') return
    const d = p2d && typeof p2d.d === 'string' ? p2d.d : ''
    if (!d) return
    const rgba = packCSSColor(this.strokeStyle, 1.0)
    if ((rgba & 255) === 0) return
    const cap = this.lineCap === 'round' ? 1 : this.lineCap === 'square' ? 2 : 0
    const join = this.lineJoin === 'round' ? 1 : this.lineJoin === 'bevel' ? 2 : 0
    this.w.u8(3)
    this.w.u32(this.intern(d, false))
    this.w.f32(this.globalAlpha)
    this.w.u8(4)
    this.w.u32(0)
    this.w.u32(rgba)
    this.w.f32(this.lineWidth)
    this.w.u8(cap)
    this.w.u8(join)
    this.w.i32(-1)
    const dLen = this.lineDash.length
    this.w.u8(dLen)
    for (let k = 0; k < dLen; k++) this.w.f32(this.lineDash[k])
  }

  private emitText(text: string, x: number, y: number, isStroke: boolean) {
    if (!text || this.globalAlpha <= 0.002) return
    const style = isStroke ? this.strokeStyle : this.fillStyle
    if (typeof style !== 'string') return
    const rgba = packCSSColor(style, 1.0)
    if ((rgba & 255) === 0) return
    if (isStroke && this.lineWidth <= 0.05) return
    const alignCode = this.textAlign === 'center' || this.textAlign === 'middle' ? 1 : this.textAlign === 'right' || this.textAlign === 'end' ? 2 : 0
    const baseCode = this.textBaseline === 'middle' || this.textBaseline === 'central' ? 1 : this.textBaseline === 'top' || this.textBaseline === 'hanging' ? 2 : this.textBaseline === 'bottom' || this.textBaseline === 'text-after-edge' ? 3 : 0
    this.w.u8(4)
    this.w.u32(this.intern(text, false))
    this.w.u32(this.intern(this.font, true))
    this.w.f32(x)
    this.w.f32(y)
    this.w.f32(this.globalAlpha)
    this.w.u8(alignCode)
    this.w.u8(baseCode)
    this.w.u8(isStroke ? 2 : 1)
    this.w.u32(isStroke ? 0 : rgba)
    this.w.u32(isStroke ? rgba : 0)
    this.w.f32(isStroke ? this.lineWidth : 0)
  }

  fillText(text: string, x: number, y: number) {
    this.emitText(String(text ?? ''), x, y, false)
  }

  strokeText(text: string, x: number, y: number) {
    this.emitText(String(text ?? ''), x, y, true)
  }

  createPattern() { return { setTransform() {} } }
  createRadialGradient() { return { addColorStop() {} } }
  createLinearGradient() { return { addColorStop() {} } }
}

// 4. Kernel state (retains only the active module's DisplayList for dynamic viewport LOD & labels)
let bootPromise: Promise<void> | null = null
let booted = false

let currentWorld: World | null = null
let currentRivers: SmoothRiver[] = []
let currentWorldCache: WorldCache = {}
let currentWorldEdits: WorldEdits = {}
let currentTerrainEditRev = 0
let currentWorldDisplayList: DisplayList | null = null

let currentSettlement: Settlement | null = null
let currentSettlementView: Settlement | null = null
let currentSettlementHistory: SettlementHistory | null = null
let currentSettlementRegions: SettleRegion[] = []
let currentSettlementDisplayList: DisplayList | null = null

let currentGrowState: GrowState | null = null
let currentGrowDriver: GrowDriver | null = null
let currentGrowHorizon = 3000
let currentGrowSettlement: Settlement | null = null
let currentGrowDisplayList: DisplayList | null = null

const measurer = makeHeadlessCanvas(1, 1).getContext() as unknown as CanvasRenderingContext2D

// Pure-JS Base64 helpers (bare JSC has no btoa)
const B64_CHARS = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
function bytesToB64(bytes: Uint8Array): string {
  let out = ''
  const len = bytes.length
  for (let i = 0; i < len; i += 3) {
    const a = bytes[i]
    const b = i + 1 < len ? bytes[i + 1] : 0
    const c = i + 2 < len ? bytes[i + 2] : 0
    const n = (a << 16) | (b << 8) | c
    out += B64_CHARS[(n >> 18) & 63]
    out += B64_CHARS[(n >> 12) & 63]
    out += i + 1 < len ? B64_CHARS[(n >> 6) & 63] : '='
    out += i + 2 < len ? B64_CHARS[n & 63] : '='
  }
  return out
}

function b64ToBytes(str: string): Uint8Array {
  const s = String(str).replace(/[\t\n\f\r ]+/g, '').replace(/=+$/, '')
  const out = new Uint8Array(Math.floor((s.length * 3) / 4))
  let p = 0
  for (let i = 0; i < s.length; ) {
    const a = B64_CHARS.indexOf(s[i++])
    const b = B64_CHARS.indexOf(s[i++])
    const c = i < s.length ? B64_CHARS.indexOf(s[i++]) : -1
    const d = i < s.length ? B64_CHARS.indexOf(s[i++]) : -1
    const n = (a << 18) | (b << 12) | ((c < 0 ? 0 : c) << 6) | (d < 0 ? 0 : d)
    if (p < out.length) out[p++] = (n >> 16) & 255
    if (c >= 0 && p < out.length) out[p++] = (n >> 8) & 255
    if (d >= 0 && p < out.length) out[p++] = n & 255
  }
  return out
}

function ensureBoot(): Promise<void> {
  if (booted) return Promise.resolve()
  if (!bootPromise) {
    const paperLayer = {
      cartography: eager((host) => {
        ATLAS_STYLES.forEach((s, i) => host.add(AtlasStyles, s.id, s, { default: i === 0 }))
      }),
    }
    const disabled: string[] = Array.isArray(g.__storykitDisabledPlugins)
      ? g.__storykitDisabledPlugins.map(String)
      : []
    const defaultOff = PLUGINS.filter((p) => p.dev).map((p) => p.id)
    const offSet = Array.from(new Set([...defaultOff, ...disabled]))
    const { enabled } = resolveEnabled(PLUGINS, offSet)
    bootPromise = boot({
      manifests: PLUGINS,
      enabled,
      layers: { world: WORLD, settlement: SETTLEMENT, town3d: TOWN3D, paper: paperLayer },
    }).then(() => {
      booted = true
    })
  }
  return bootPromise
}

ensureBoot()

function summarizeContinents(w: World | null): { id: number; name: string; zh: string; ja: string; cells: number }[] {
  const reg = currentWorldEdits.regions
  const meta = currentWorldEdits.regionMeta
  if (!reg || !meta || !w) return []
  const counts = new Map<number, number>()
  for (let i = 0; i < reg.length; i++) {
    const r = reg[i]
    if (r >= 0) counts.set(r, (counts.get(r) ?? 0) + 1)
  }
  return meta.map((m, idx) => ({
    id: idx,
    name: m?.name ?? `Continent ${idx + 1}`,
    zh: m?.zh ?? m?.name ?? `大陆 ${idx + 1}`,
    ja: m?.ja ?? m?.zh ?? m?.name ?? '',
    cells: counts.get(idx) ?? 0,
  }))
}

function serializeAreas(areas: Area[] | undefined) {
  return (areas ?? []).map((a) => ({
    id: a.id,
    kind: a.kind,
    name: a.name,
    zh: a.zh,
    ja: a.ja ?? '',
    at: a.at,
    poly: a.poly,
    cells: a.cells,
  }))
}

function summarizeWorld(w: World) {
  const allCities: {
    index: number
    name: string
    zh: string
    ja: string
    x: number
    y: number
    kind: string
    realmName: string
  }[] = []
  for (let i = 0; i < w.labels.length; i++) {
    const l = w.labels[i]
    if (isSettlement(l)) {
      const gx = Math.max(0, Math.min(w.W - 1, Math.round(l.x)))
      const gy = Math.max(0, Math.min(w.H - 1, Math.round(l.y)))
      const rIdx = w.realm[gy * w.W + gx]
      const rName = rIdx >= 0 && rIdx < w.realms.length ? placeName(w.realms[rIdx]) : ''
      allCities.push({
        index: i,
        name: placeName(l),
        zh: l.zh ?? l.name,
        ja: l.ja ?? '',
        x: l.x,
        y: l.y,
        kind: l.kind,
        realmName: rName,
      })
    }
  }

  let human: any = null
  if (w.political) {
    const pl = w.political
    const setting = settingOf(w.params)
    const sumX = new Float64Array(w.realms.length)
    const sumY = new Float64Array(w.realms.length)
    const cnt = new Int32Array(w.realms.length)
    for (let y = 0; y < w.H; y += 2) {
      for (let x = 0; x < w.W; x += 2) {
        const ri = w.realm[y * w.W + x]
        if (ri >= 0 && ri < w.realms.length) {
          sumX[ri] += x
          sumY[ri] += y
          cnt[ri]++
        }
      }
    }
    const realmList = w.realms
      .map((r, i) => {
        const counties = pl.counties.filter((c) => c.realm === i).length
        const provinces = pl.provinces ? pl.provinces.filter((p) => p.realm === i).length : 0
        const polId = realmPolity(setting, pl.cultures, r)
        const terms = polities.get(polId)?.terms
        const cx = cnt[i] > 0 ? sumX[i] / cnt[i] : w.W * 0.5
        const cy = cnt[i] > 0 ? sumY[i] / cnt[i] : w.H * 0.5
        return {
          i,
          name: r.name,
          zh: r.zh ?? r.name,
          ja: r.ja ?? '',
          counties,
          provinces,
          roleName: terms ? t(terms.name) : '',
          x: Math.round(cx * 10) / 10,
          y: Math.round(cy * 10) / 10,
        }
      })
      .sort((a, b) => b.counties - a.counties)

    human = {
      towns: allCities.length,
      counties: pl.counties.length,
      provinces: pl.provinces?.length ?? 0,
      cultures: pl.cultures.length,
      realms: realmList,
    }
  }

  return {
    W: w.W,
    H: w.H,
    seed: w.params.seed,
    title: worldTitle(w),
    worldName: w.worldName,
    worldNameZh: w.worldNameZh,
    worldNameJa: w.worldNameJa ?? w.worldName,
    landPercent: Math.round((w.stats?.land ?? 0) * 1000) / 10,
    maxElevationKm: Math.round((w.stats?.peak ?? 0) * 100) / 100,
    trenchKm: Math.round((w.stats?.trench ?? 0) * 100) / 100,
    lakesCount: w.stats?.lakes ?? 0,
    spanKm: Math.round(w.W * (w.kmPerCell ?? 0)),
    riversCount: w.rivers.length,
    realmsCount: w.realms.length,
    citiesCount: allCities.length,
    labelsCount: w.labels.length,
    kmPerCell: w.kmPerCell,
    hasFrozenTerrain: !!currentWorldEdits.frozen,
    hasSketch: !!currentWorldEdits.sketch,
    hasClimateEdits: !!(currentWorldEdits.temp || currentWorldEdits.rain),
    hasRegionEdits: !!currentWorldEdits.regions,
    realms: w.realms.slice(0, 32).map((r) => ({
      name: placeName(r),
      color: r.color ?? 0,
      cells: r.area ?? 0,
    })),
    cities: allCities.slice(0, 400),
    editableLabels: w.labels.slice(0, 400).map((l, i) => ({
      index: i,
      kind: l.kind,
      name: l.name,
      zh: l.zh ?? l.name,
      ja: l.ja ?? '',
      x: l.x,
      y: l.y,
    })),
    human,
    continents: summarizeContinents(w),
    areas: serializeAreas(currentWorldEdits.areas),
    params: w.params,
  }
}

function summarizeSettlement(st: Settlement, elapsedMs: number) {
  const stats = st.stats ?? ({} as any)
  const pop = stats.population ?? st.params.population ?? 0
  const areaHa = Math.round(((stats.area ?? 0) / 10000) * 10) / 10
  const density = areaHa > 0 ? Math.round(pop / areaHa) : 0
  const spanKm = Math.round((Math.max(st.width, st.height) / 1000) * 100) / 100
  const gates = (st.walls ?? []).reduce((acc, w) => acc + (w.gates?.length ?? 0), 0)
  const crossings = st.crossings?.length ?? 0
  const env = featureEnv(st.params, st.params.walls !== 'none')
  const resolved = resolveCounts(st.params, env)
  const luStats = landUseStats(st).map((u) => {
    const def = LAND_USES.find((d) => d.id === u.id)
    return {
      id: u.id,
      name: def ? t(def.name) : u.id,
      color: landUseColor(u.id, false),
      ha: Math.round(u.ha * 10) / 10,
      share: Math.round(u.share * 1000) / 10,
    }
  })
  const pStats = peopleStats(st).map((gr) => ({
    name: t(gr.name),
    households: gr.households,
    people: gr.people,
    trades: gr.trades.map((tr) => ({
      name: t(tr.name),
      households: tr.households,
      people: tr.people,
    })),
  }))
  const regs = currentSettlementRegions.map((r) => ({
    id: r.id,
    name: r.name.en,
    zh: r.name.zh,
    ja: r.name.ja ?? '',
    at: r.at,
    poly: r.poly,
    size: r.size,
  }))
  return {
    elapsedMs,
    title: settlementTitle(st),
    name: st.name,
    nameZh: st.nameZh,
    nameJa: st.nameJa,
    population: pop,
    culture: st.params.culture,
    width: st.width,
    height: st.height,
    wardsCount: st.wards?.length ?? 0,
    buildingsCount: st.buildings?.length ?? 0,
    roadsCount: st.roads?.length ?? 0,
    houses: stats.houses ?? 0,
    households: stats.households ?? 0,
    areaHa,
    densityPerHa: density,
    spanKm,
    gatesCount: gates,
    crossingsCount: crossings,
    resolvedCounts: resolved,
    landUseStats: luStats,
    peopleStats: pStats,
    regions: regs,
    params: st.params,
  }
}

const GROW_USE_LABELS: Record<string, [string, string, string]> = {
  home: ['住处', 'Home', '住居'],
  field: ['农田', 'Field', '農地'],
  shop: ['铺子', 'Shop', '商店'],
  yard: ['料场', 'Yard', '資材置場'],
  hall: ['公所', 'Hall', '集会所'],
  center: ['村心', 'Center', '中心'],
  public: ['公共', 'Public', '公共'],
  civic: ['市政', 'Civic', '市政'],
  craft: ['工坊', 'Craft', '工房'],
  market: ['集市', 'Market', '市場'],
  temple: ['祠庙', 'Temple', '社寺'],
  harbor: ['码头', 'Harbor', '港'],
}

const GROW_ROAD_LABELS: Record<string, [string, string, string]> = {
  highway: ['官道', 'Highway', '街道'],
  main: ['大路', 'Main Road', '大通り'],
  street: ['街', 'Street', '街路'],
  lane: ['巷', 'Lane', '路地'],
  alley: ['窄巷', 'Alley', '裏道'],
  path: ['小径', 'Path', '小道'],
}

function localizedTriple(tri: [string, string, string] | undefined, fallback: string): string {
  if (!tri) return fallback
  if (getCurrentLang === 'zh') return tri[0]
  if (getCurrentLang === 'ja') return tri[2]
  return tri[1]
}

function summarizeGrow(s: GrowState, d: GrowDriver, elapsedMs: number) {
  const builtLots = s.lots.filter((l) => l.state === 'built')
  const homes = builtLots.filter((l) => l.use === 'home').length
  const fields = builtLots.filter((l) => l.use === 'field').length
  const pop = s.plan ? Math.round(s.plan.pop) : homes * 5
  const households = Math.max(homes, Math.round(pop / 4.5))

  const useMap = new Map<string, { total: number; manual: number }>()
  for (const l of builtLots) {
    const cur = useMap.get(l.use) ?? { total: 0, manual: 0 }
    cur.total++
    if (!l.ref) cur.manual++
    useMap.set(l.use, cur)
  }
  const lotsByUse = Array.from(useMap.entries()).map(([use, v]) => ({
    use,
    name: localizedTriple(GROW_USE_LABELS[use], use),
    total: v.total,
    manual: v.manual,
  }))

  const roadMap = new Map<string, { count: number; manual: number; lengthM: number }>()
  for (const r of s.roads) {
    const cur = roadMap.get(r.kind) ?? { count: 0, manual: 0, lengthM: 0 }
    cur.count++
    if (r.id < WAY_ID) cur.manual++
    let len = 0
    for (let i = 1; i < r.pts.length; i++) {
      len += Math.hypot(r.pts[i][0] - r.pts[i - 1][0], r.pts[i][1] - r.pts[i - 1][1])
    }
    cur.lengthM += len
    roadMap.set(r.kind, cur)
  }
  const roadsByKind = Array.from(roadMap.entries()).map(([kind, v]) => ({
    kind,
    name: localizedTriple(GROW_ROAD_LABELS[kind], kind),
    count: v.count,
    manual: v.manual,
    lengthM: Math.round(v.lengthM),
  }))

  const sz = s.terrain.size ?? [0, 0]
  return {
    elapsedMs,
    seed: s.seed,
    culture: s.terrain.culture,
    tick: d.tick,
    population: pop,
    households,
    horizon: currentGrowHorizon,
    lotsCount: builtLots.length,
    fieldsCount: fields,
    roadsCount: s.roads.length,
    completed: d.fails >= 8 || (s.plan ? s.plan.pop >= currentGrowHorizon : false),
    width: sz[0] || 600,
    height: sz[1] || 600,
    flat: !!(s.terrain as any).flat,
    lotsByUse,
    roadsByKind,
  }
}

function parseHexOrRgb(str: string): [number, number, number] {
  const hex = /^#([0-9a-f]{6})$/i.exec(str.trim())
  if (hex) {
    const v = parseInt(hex[1], 16)
    return [(v >> 16) & 255, (v >> 8) & 255, v & 255]
  }
  const m = /rgb\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*\)/i.exec(str)
  if (m) return [+m[1], +m[2], +m[3]]
  return [238, 232, 218]
}

const StoryKitKernel = {
  isBooted(): boolean {
    return booted
  },

  async init(): Promise<boolean> {
    await ensureBoot()
    return true
  },

  setLang(lg: Lang) {
    setLang(lg)
  },

  getLang(): Lang {
    return getCurrentLang
  },

  setFontPreset(id: string) {
    setFontPreset(id)
  },

  getNamingChoicesJSON(settingId: string): string {
    return JSON.stringify(
      namingChoices({ setting: settingId || DEFAULT_PARAMS.setting }).map((n) => ({
        id: n.id,
        name: t(n.label),
        tip: t(n.tip),
      })),
    )
  },

  getCatalogJSON(): string {
    const styles = atlasStyles.all().map((s) => ({
      id: s.id,
      name: t(s.name),
      desc: t(s.desc),
      paper: [Math.round(s.paper[0]), Math.round(s.paper[1]), Math.round(s.paper[2])],
    }))
    const sThemes = settleThemes.all().map((s) => ({
      id: s.id,
      name: t(s.name),
      desc: t(s.desc),
      paper: parseHexOrRgb(s.paper),
    }))
    const cultList = cultures.all().map((c) => ({
      id: c.id,
      name: t(c.name),
      desc: t(c.desc),
    }))
    const settingList = settings.all().map((s) => ({
      id: s.id,
      name: t(s.name),
      desc: t(s.desc),
    }))
    const namings = namingChoices({ setting: DEFAULT_PARAMS.setting }).map((n) => ({
      id: n.id,
      name: t(n.label),
      tip: t(n.tip),
    }))
    const reqSet = new Set(requiredPlugins())
    const actSet = new Set(activePlugins())
    const plugins = PLUGINS.map((p) => ({
      id: p.id,
      name: p.name[getCurrentLang] ?? p.name.en,
      desc: p.desc[getCurrentLang] ?? p.desc.en,
    }))
    const pluginInfos = PLUGINS.map((p) => ({
      id: p.id,
      name: p.name[getCurrentLang] ?? p.name.en,
      desc: p.desc[getCurrentLang] ?? p.desc.en,
      dev: !!p.dev,
      required: reqSet.has(p.id),
      enabled: actSet.has(p.id),
      requires: p.requires ?? [],
    }))
    const fontPresets = FONT_PRESETS.map((f) => ({
      id: f.id,
      name: t(f.name),
      desc: t(f.desc ?? ''),
    }))
    const settlementFunctions = FUNCTIONS.map((f) => ({
      id: f.id,
      name: t(f.name),
      desc: t(f.desc ?? ''),
    }))
    const settlementMotifs = MOTIF_INFO.map((m) => ({
      id: m.id,
      name: t(m.name),
      desc: t(m.desc ?? ''),
    }))
    const settlementPlansByCulture: Record<string, { id: string; name: string; desc: string }[]> = {}
    for (const c of cultures.all()) {
      settlementPlansByCulture[c.id] = planChoices(c.id as any).map((p) => ({
        id: p.id,
        name: t(p.name),
        desc: t(p.desc ?? ''),
      }))
    }
    const settlementFeatureGroups = GROUPS.map((gr) => ({
      id: gr.id,
      name: t(gr.name),
    }))
    const settlementFeatures = FEATURES.map((f) => ({
      id: f.id,
      group: f.group,
      name: t(f.name),
      magic: f.magic ?? 0,
      minPop: 0,
    }))
    const landUses = LAND_USES.map((u) => ({
      id: u.id,
      name: t(u.name),
      color: landUseColor(u.id, false),
    }))
    return JSON.stringify({
      lang: getCurrentLang,
      defaultWorldParams: DEFAULT_PARAMS,
      defaultSettlementParams: { ...DEFAULT_SETTLEMENT, culture: cultures.defaultId() },
      atlasStyles: styles,
      settleThemes: sThemes,
      cultures: cultList,
      settings: settingList,
      namingStyles: namings,
      plugins,
      pluginInfos,
      fontPresets,
      settlementFunctions,
      settlementMotifs,
      settlementPlansByCulture,
      settlementFeatureGroups,
      settlementFeatures,
      landUses,
      biomes: BIOME_NAMES,
    })
  },

  async prepareEarth(res: EarthRes = '15m'): Promise<boolean> {
    await Promise.all([loadEarth(), loadEarthGrid(res), loadEarthFeatures()])
    return true
  },

  generateWorldJSON(paramsJSON: string, hasTerrainEdit = false): string {
    const input = paramsJSON ? JSON.parse(paramsJSON) : {}
    const params: WorldParams = { ...DEFAULT_PARAMS, ...input }
    normalizeParams(params)

    const expected = params.width * params.height
    if (hasTerrainEdit && g.__storykitTerrainEdit instanceof Float32Array && g.__storykitTerrainEdit.length === expected) {
      currentTerrainEditRev++
      currentWorldEdits.terrain = new Float32Array(g.__storykitTerrainEdit)
      currentWorldEdits.terrainRev = currentTerrainEditRev
    } else if (!hasTerrainEdit) {
      delete currentWorldEdits.terrain
      delete currentWorldEdits.terrainRev
    }

    // Clear grid-sized edits if dimensions changed
    if (currentWorldEdits.temp && currentWorldEdits.temp.length !== expected) delete currentWorldEdits.temp
    if (currentWorldEdits.rain && currentWorldEdits.rain.length !== expected) delete currentWorldEdits.rain
    if (currentWorldEdits.regions && currentWorldEdits.regions.length !== expected) {
      delete currentWorldEdits.regions
      delete currentWorldEdits.regionMeta
    }
    if (currentWorldEdits.sketch && currentWorldEdits.sketch.land.length !== expected) {
      delete currentWorldEdits.sketch
      delete currentWorldEdits.sketchRev
    }
    if (currentWorldEdits.frozen && currentWorldEdits.frozen.elev.length !== expected) {
      delete currentWorldEdits.frozen
      delete currentWorldEdits.frozenRev
    }

    // Pass worker-safe edits (areas are post-gen visual overlay)
    const runEdits: WorldEdits = { ...currentWorldEdits, areas: undefined }
    const t0 = g.performance.now()
    const world = generateWorld(params, () => {}, runEdits, currentWorldCache)
    const rivers = smoothRivers(world)
    const elapsedMs = Math.round(g.performance.now() - t0)

    currentWorld = world
    currentRivers = rivers

    if (!currentWorldEdits.areas || currentWorldEdits.areas.length === 0) {
      currentWorldEdits.areas = inferAreas(world)
    }

    g.__storykitWorldBuffers = {
      W: world.W,
      H: world.H,
      elevation: world.elevation,
      water: world.water,
      biome: world.biome,
      coastDist: world.coastDist,
      temperature: world.temperature,
      precipitation: world.precipitation,
      flow: world.flow,
      realm: world.realm,
    }

    return JSON.stringify({
      elapsedMs,
      ...summarizeWorld(world),
    })
  },

  applyClimateBrushJSON(tool: string, gx: number, gy: number, radius: number, strength = 0.6): string {
    if (!currentWorld) throw new Error('No world generated')
    const W = currentWorld.W
    const H = currentWorld.H
    const N = W * H
    const isTemp = tool === 'warm' || tool === 'cool'
    const sign = tool === 'warm' || tool === 'wet' ? 1 : -1
    if (isTemp) {
      if (!currentWorldEdits.temp || currentWorldEdits.temp.length !== N) {
        currentWorldEdits.temp = new Float32Array(N)
      }
    } else {
      if (!currentWorldEdits.rain || currentWorldEdits.rain.length !== N) {
        currentWorldEdits.rain = new Float32Array(N)
      }
    }
    const buf = isTemp ? currentWorldEdits.temp! : currentWorldEdits.rain!
    const r = Math.max(2, radius)
    const r2 = r * r
    const step = (isTemp ? 20 : 2) * Math.max(0.05, Math.min(1.0, strength)) * 0.1 * sign
    const x0 = Math.max(0, Math.floor(gx - r))
    const x1 = Math.min(W - 1, Math.ceil(gx + r))
    const y0 = Math.max(0, Math.floor(gy - r))
    const y1 = Math.min(H - 1, Math.ceil(gy + r))
    for (let y = y0; y <= y1; y++) {
      const dy = y - gy
      for (let x = x0; x <= x1; x++) {
        const dx = x - gx
        const d2 = dx * dx + dy * dy
        if (d2 >= r2) continue
        const tFall = 1 - d2 / r2
        const f = tFall * tFall
        const idx = y * W + x
        buf[idx] = isTemp
          ? Math.max(-40, Math.min(40, buf[idx] + step * f))
          : Math.max(-3, Math.min(3, buf[idx] + step * f))
      }
    }
    return JSON.stringify({ ok: true })
  },

  clearClimateEdits() {
    delete currentWorldEdits.temp
    delete currentWorldEdits.rain
  },

  autoContinentsJSON(neck = 10): string {
    if (!currentWorld) throw new Error('No world generated')
    const w = currentWorld
    const N = w.W * w.H
    const land = new Uint8Array(N)
    let landN = 0
    for (let i = 0; i < N; i++) {
      if (w.elevation[i] > 0) {
        land[i] = 1
        landN++
      }
    }
    const regions = autoContinents(land, w.coastDist, w.W, w.H, neck * (w.W / 1024), Math.max(400, landN * 0.02))
    let maxId = -1
    for (let i = 0; i < regions.length; i++) if (regions[i] > maxId) maxId = regions[i]
    const meta: { name: string; zh: string; ja?: string }[] = []
    for (let k = 0; k <= maxId; k++) {
      meta.push({ name: `Continent ${k + 1}`, zh: `大陆 ${k + 1}`, ja: `大陸 ${k + 1}` })
    }
    currentWorldEdits.regions = regions
    currentWorldEdits.regionMeta = meta
    if (g.__storykitWorldBuffers) {
      g.__storykitWorldBuffers.regions = regions
    }
    return JSON.stringify(summarizeContinents(w))
  },

  applyContinentBrushJSON(tool: string, continentId: number, gx: number, gy: number, radius: number): string {
    if (!currentWorld) throw new Error('No world generated')
    const w = currentWorld
    const W = w.W
    const H = w.H
    const N = W * H
    if (!currentWorldEdits.regions || currentWorldEdits.regions.length !== N) {
      const init = new Int16Array(N)
      init.fill(-1)
      currentWorldEdits.regions = init
      currentWorldEdits.regionMeta = []
    }
    const reg = currentWorldEdits.regions
    const meta = currentWorldEdits.regionMeta!
    let sel = continentId
    const cx = Math.max(0, Math.min(W - 1, Math.round(gx)))
    const cy = Math.max(0, Math.min(H - 1, Math.round(gy)))

    if (tool === 'pick') {
      sel = reg[cy * W + cx]
    } else if (tool === 'continent') {
      const existing = reg[cy * W + cx]
      if (existing >= 0) {
        sel = existing
      } else if (w.elevation[cy * W + cx] > 0) {
        const land = new Uint8Array(N)
        for (let i = 0; i < N; i++) if (w.elevation[i] > 0) land[i] = 1
        const cells = floodLand(land, reg, W, H, cy * W + cx, -1)
        if (cells.length > 0) {
          sel = meta.length
          meta.push({ name: `Continent ${sel + 1}`, zh: `大陆 ${sel + 1}`, ja: `大陸 ${sel + 1}` })
          for (const idx of cells) reg[idx] = sel
        }
      }
    } else {
      const targetVal = tool === 'remove' ? -1 : sel
      if (targetVal >= 0 || tool === 'remove') {
        const r = Math.max(2, radius)
        const r2 = r * r
        const x0 = Math.max(0, Math.floor(gx - r))
        const x1 = Math.min(W - 1, Math.ceil(gx + r))
        const y0 = Math.max(0, Math.floor(gy - r))
        const y1 = Math.min(H - 1, Math.ceil(gy + r))
        for (let y = y0; y <= y1; y++) {
          const dy = y - gy
          for (let x = x0; x <= x1; x++) {
            const dx = x - gx
            if (dx * dx + dy * dy > r2) continue
            const idx = y * W + x
            if (w.elevation[idx] > 0) reg[idx] = targetVal
          }
        }
      }
    }
    if (g.__storykitWorldBuffers) {
      g.__storykitWorldBuffers.regions = reg
    }
    return JSON.stringify({ selectedId: sel, continents: summarizeContinents(w) })
  },

  renameContinentJSON(id: number, name: string, zh: string, ja: string): string {
    if (!currentWorldEdits.regionMeta || id < 0 || id >= currentWorldEdits.regionMeta.length) {
      return JSON.stringify(summarizeContinents(currentWorld))
    }
    currentWorldEdits.regionMeta[id] = { name: name || `Continent ${id + 1}`, zh: zh || name, ja: ja || '' }
    return JSON.stringify(summarizeContinents(currentWorld))
  },

  deleteContinentJSON(id: number): string {
    if (currentWorldEdits.regions && currentWorldEdits.regionMeta && id >= 0 && id < currentWorldEdits.regionMeta.length) {
      const reg = currentWorldEdits.regions
      for (let i = 0; i < reg.length; i++) {
        if (reg[i] === id) reg[i] = -1
        else if (reg[i] > id) reg[i] = reg[i] - 1
      }
      currentWorldEdits.regionMeta.splice(id, 1)
    }
    return JSON.stringify(summarizeContinents(currentWorld))
  },

  getWorldAreasJSON(): string {
    if (currentWorld && (!currentWorldEdits.areas || currentWorldEdits.areas.length === 0)) {
      currentWorldEdits.areas = inferAreas(currentWorld)
    }
    return JSON.stringify(serializeAreas(currentWorldEdits.areas))
  },

  resetWorldAreasJSON(): string {
    if (!currentWorld) return '[]'
    currentWorldEdits.areas = inferAreas(currentWorld)
    return JSON.stringify(serializeAreas(currentWorldEdits.areas))
  },

  addWorldAreaJSON(kind: string, gx: number, gy: number): string {
    if (!currentWorld) return '[]'
    const areas = currentWorldEdits.areas ? [...currentWorldEdits.areas] : inferAreas(currentWorld)
    const r = Math.max(12, Math.round(currentWorld.W * 0.04))
    const poly: [number, number][] = []
    for (let k = 0; k < 8; k++) {
      const ang = (k / 8) * Math.PI * 2
      poly.push([Math.round(gx + Math.cos(ang) * r), Math.round(gy + Math.sin(ang) * r)])
    }
    const id = `area_${Date.now()}_${areas.length}`
    areas.push({
      id,
      kind: kind as AreaKind,
      name: `New ${kind}`,
      zh: `新${kind}`,
      ja: '',
      at: [gx, gy],
      poly,
      cells: Math.round(Math.PI * r * r),
    })
    currentWorldEdits.areas = areas
    return JSON.stringify(serializeAreas(areas))
  },

  updateWorldAreaJSON(areaJSON: string): string {
    const incoming = JSON.parse(areaJSON)
    const areas = currentWorldEdits.areas ? [...currentWorldEdits.areas] : currentWorld ? inferAreas(currentWorld) : []
    const idx = areas.findIndex((a) => a.id === incoming.id)
    if (idx >= 0) {
      areas[idx] = {
        ...areas[idx],
        kind: incoming.kind ?? areas[idx].kind,
        name: incoming.name ?? areas[idx].name,
        zh: incoming.zh ?? areas[idx].zh,
        ja: incoming.ja ?? areas[idx].ja,
        at: incoming.at ?? areas[idx].at,
        poly: incoming.poly ?? areas[idx].poly,
      }
    }
    currentWorldEdits.areas = areas
    return JSON.stringify(serializeAreas(areas))
  },

  deleteWorldAreaJSON(id: string): string {
    const areas = (currentWorldEdits.areas ?? []).filter((a) => a.id !== id)
    currentWorldEdits.areas = areas
    return JSON.stringify(serializeAreas(areas))
  },

  addCustomPlaceJSON(name: string, kind: string, gx: number, gy: number): string {
    if (!currentWorld) throw new Error('No world generated')
    const base = currentWorldEdits.labels ? [...currentWorldEdits.labels] : [...currentWorld.labels]
    const lbl: Label = {
      kind: (kind === 'capital' ? 'capital' : 'city') as Label['kind'],
      name: name || 'New Town',
      zh: name || '新城镇',
      ja: name || '',
      x: gx,
      y: gy,
      angle: 0,
      weight: kind === 'capital' ? 1.0 : 0.65,
      span: 0,
      anno: true,
    }
    base.push(lbl)
    currentWorldEdits.labels = base
    currentWorld.labels = base
    return JSON.stringify({ elapsedMs: 0, ...summarizeWorld(currentWorld) })
  },

  renamePlaceJSON(labelIndex: number, name: string, zh: string, ja: string, kind: string): string {
    if (!currentWorld) throw new Error('No world generated')
    const base = currentWorldEdits.labels ? [...currentWorldEdits.labels] : [...currentWorld.labels]
    if (labelIndex >= 0 && labelIndex < base.length) {
      base[labelIndex] = {
        ...base[labelIndex],
        name: name || base[labelIndex].name,
        zh: zh || base[labelIndex].zh,
        ja: ja || base[labelIndex].ja,
        kind: (kind === 'capital' || kind === 'city' ? kind : base[labelIndex].kind) as Label['kind'],
      }
      currentWorldEdits.labels = base
      currentWorld.labels = base
    }
    return JSON.stringify({ elapsedMs: 0, ...summarizeWorld(currentWorld) })
  },

  deletePlaceJSON(labelIndex: number): string {
    if (!currentWorld) throw new Error('No world generated')
    const base = currentWorldEdits.labels ? [...currentWorldEdits.labels] : [...currentWorld.labels]
    if (labelIndex >= 0 && labelIndex < base.length) {
      base.splice(labelIndex, 1)
      currentWorldEdits.labels = base
      currentWorld.labels = base
    }
    return JSON.stringify({ elapsedMs: 0, ...summarizeWorld(currentWorld) })
  },

  movePlaceJSON(labelIndex: number, gx: number, gy: number): string {
    if (!currentWorld) throw new Error('No world generated')
    const base = currentWorldEdits.labels ? [...currentWorldEdits.labels] : [...currentWorld.labels]
    if (labelIndex >= 0 && labelIndex < base.length) {
      base[labelIndex] = { ...base[labelIndex], x: gx, y: gy }
      currentWorldEdits.labels = base
      currentWorld.labels = base
    }
    return JSON.stringify({ elapsedMs: 0, ...summarizeWorld(currentWorld) })
  },

  clearAllWorldEditsJSON(): string {
    currentWorldEdits = {}
    currentTerrainEditRev++
    if (g.__storykitWorldBuffers) {
      delete g.__storykitWorldBuffers.regions
    }
    return JSON.stringify({ ok: true })
  },

  freezeWorldTerrainJSON(freeze: boolean): string {
    if (!currentWorld) return JSON.stringify({ frozen: false })
    if (freeze) {
      const st = currentWorldCache.stage
      if (st) {
        currentWorldEdits.frozen = {
          elev: new Float32Array(st.elev),
          basins: st.basins.map((b) => ({ ...b })),
          seed: currentWorld.params.seed,
          terrainVariant: currentWorld.params.terrainVariant,
        }
        currentWorldEdits.frozenRev = Date.now()
      }
    } else {
      delete currentWorldEdits.frozen
      delete currentWorldEdits.frozenRev
      currentTerrainEditRev++
      currentWorldEdits.terrainRev = currentTerrainEditRev
    }
    return JSON.stringify({ frozen: !!currentWorldEdits.frozen })
  },

  initWorldSketchJSON(fromCurrent: boolean): string {
    if (!currentWorld) throw new Error('No world generated')
    if (fromCurrent) {
      currentWorldEdits.sketch = sketchFromWorld(
        currentWorld.elevation,
        currentWorld.W,
        currentWorld.H,
        currentWorld.kmPerCell || 10,
      )
    } else {
      currentWorldEdits.sketch = {
        land: new Float32Array(currentWorld.W * currentWorld.H),
        ranges: [],
      }
    }
    bumpSketch(currentWorldEdits)
    return JSON.stringify({ hasSketch: true })
  },

  paintWorldSketchJSON(
    tool: string,
    gx: number,
    gy: number,
    radius: number,
    height = RANGE_DEFAULT.height,
    widthKm = RANGE_DEFAULT.width,
  ): string {
    if (!currentWorld) throw new Error('No world generated')
    if (!currentWorldEdits.sketch || currentWorldEdits.sketch.land.length !== currentWorld.W * currentWorld.H) {
      currentWorldEdits.sketch = sketchFromWorld(
        currentWorld.elevation,
        currentWorld.W,
        currentWorld.H,
        currentWorld.kmPerCell || 10,
      )
    }
    if (tool === 'land' || tool === 'sea') {
      paintLand(
        currentWorldEdits.sketch.land,
        currentWorld.W,
        currentWorld.H,
        gx,
        gy,
        Math.max(3, radius),
        tool === 'land' ? 1 : 0,
        0.85,
      )
    } else if (tool === 'ridge') {
      currentWorldEdits.sketch.ranges.push({
        pts: [gx - radius * 0.6, gy, gx, gy, gx + radius * 0.6, gy],
        height: Math.max(0.2, Math.min(2.0, height)),
        width: Math.max(30, Math.min(400, widthKm)),
      })
    }
    bumpSketch(currentWorldEdits)
    return JSON.stringify({ ok: true })
  },

  clearWorldSketchJSON(): string {
    delete currentWorldEdits.sketch
    delete currentWorldEdits.sketchRev
    return JSON.stringify({ hasSketch: false })
  },

  exportWorldEditsJSON(): string {
    const payload: Record<string, any> = {}
    if (currentWorldEdits.terrain) payload.terrain = bytesToB64(new Uint8Array(currentWorldEdits.terrain.buffer, currentWorldEdits.terrain.byteOffset, currentWorldEdits.terrain.byteLength))
    if (currentWorldEdits.temp) payload.temp = bytesToB64(new Uint8Array(currentWorldEdits.temp.buffer, currentWorldEdits.temp.byteOffset, currentWorldEdits.temp.byteLength))
    if (currentWorldEdits.rain) payload.rain = bytesToB64(new Uint8Array(currentWorldEdits.rain.buffer, currentWorldEdits.rain.byteOffset, currentWorldEdits.rain.byteLength))
    if (currentWorldEdits.regions) {
      payload.regions = bytesToB64(new Uint8Array(currentWorldEdits.regions.buffer, currentWorldEdits.regions.byteOffset, currentWorldEdits.regions.byteLength))
      payload.regionMeta = currentWorldEdits.regionMeta ?? []
    }
    if (currentWorldEdits.labels) payload.labels = currentWorldEdits.labels
    if (currentWorldEdits.areas) payload.areas = currentWorldEdits.areas
    if (currentWorldEdits.sketch) {
      const sl = currentWorldEdits.sketch.land
      payload.sketch = {
        land: bytesToB64(new Uint8Array(sl.buffer, sl.byteOffset, sl.byteLength)),
        ranges: currentWorldEdits.sketch.ranges,
      }
    }
    return JSON.stringify(payload)
  },

  importWorldEditsJSON(json: string): string {
    const p = json ? JSON.parse(json) : {}
    const next: WorldEdits = {}
    if (typeof p.terrain === 'string') {
      const u = b64ToBytes(p.terrain)
      next.terrain = new Float32Array(u.buffer, u.byteOffset, Math.floor(u.byteLength / 4))
      next.terrainRev = ++currentTerrainEditRev
    }
    if (typeof p.temp === 'string') {
      const u = b64ToBytes(p.temp)
      next.temp = new Float32Array(u.buffer, u.byteOffset, Math.floor(u.byteLength / 4))
    }
    if (typeof p.rain === 'string') {
      const u = b64ToBytes(p.rain)
      next.rain = new Float32Array(u.buffer, u.byteOffset, Math.floor(u.byteLength / 4))
    }
    if (typeof p.regions === 'string') {
      const u = b64ToBytes(p.regions)
      next.regions = new Int16Array(u.buffer, u.byteOffset, Math.floor(u.byteLength / 2))
      next.regionMeta = Array.isArray(p.regionMeta) ? p.regionMeta : []
    }
    if (Array.isArray(p.labels)) next.labels = p.labels
    if (Array.isArray(p.areas)) next.areas = p.areas
    if (p.sketch && typeof p.sketch.land === 'string') {
      const u = b64ToBytes(p.sketch.land)
      next.sketch = {
        land: new Float32Array(u.buffer, u.byteOffset, Math.floor(u.byteLength / 4)),
        ranges: Array.isArray(p.sketch.ranges) ? p.sketch.ranges : [],
      }
      bumpSketch(next)
    }
    currentWorldEdits = next
    return JSON.stringify({ ok: true })
  },

  probeWorldJSON(gx: number, gy: number): string {
    if (!currentWorld) return JSON.stringify({ title: '', rows: [] })
    const w = currentWorld
    const x = Math.max(0, Math.min(w.W - 1, Math.round(gx)))
    const y = Math.max(0, Math.min(w.H - 1, Math.round(gy)))
    const idx = y * w.W + x
    const e = w.elevation[idx]
    const water = w.water[idx]
    const isLake = !Number.isNaN(water) && e > 0
    const lat = latitudeOf(w.params, y, w.H)
    const rows: [string, string][] = []
    rows.push([t('纬度'), `${Math.abs(lat).toFixed(1)}°${lat >= 0 ? 'N' : 'S'}`])
    if (e >= 0) {
      rows.push([t('海拔'), `${Math.round(e * 1000)} m`])
      if (isLake) rows.push([t('湖面'), `${Math.round(water * 1000)} m`])
    } else {
      rows.push([t('水深'), `${Math.round(-e * 1000)} m`])
    }
    rows.push([t('年均温'), `${w.temperature[idx].toFixed(1)} °C`])
    rows.push([t('年降水'), `${Math.round(w.precipitation[idx])} mm`])
    if (w.flow[idx] > 1) rows.push([t('径流'), `${Math.round(w.flow[idx])}`])

    if (w.political) {
      const pl = w.political
      const ci = pl.county[idx]
      if (ci >= 0 && ci < pl.counties.length) {
        const c = pl.counties[ci]
        const realm = w.realms[c.realm]
        const cult = pl.cultures[c.culture]
        const setting = settingOf(w.params)
        const polId = realmPolity(setting, pl.cultures, realm, c.culture)
        const terms = polities.get(polId)?.terms
        if (realm) rows.push([terms ? t(terms.name) : t('国家'), placeName(realm)])
        if (pl.provinces && c.province >= 0 && c.province < pl.provinces.length) {
          rows.push([terms ? t(terms.province) : t('省'), placeName(pl.provinces[c.province])])
        }
        if (cult) rows.push([t('文化'), placeName(cult)])
      }
    }

    // Nearest city hit check (within ~12 cells)
    let cityIndex: number | undefined = undefined
    let bestD2 = 144
    for (let i = 0; i < w.labels.length; i++) {
      const l = w.labels[i]
      if (!isSettlement(l)) continue
      const d2 = (l.x - gx) * (l.x - gx) + (l.y - gy) * (l.y - gy)
      if (d2 < bestD2) {
        bestD2 = d2
        cityIndex = i
      }
    }

    const bName = BIOME_NAMES[w.biome[idx]] ?? ''
    return JSON.stringify({
      title: t(bName),
      rows,
      cityIndex,
    })
  },

  placeCardJSON(labelIndex: number): string {
    if (!currentWorld) throw new Error('No world generated')
    const w = currentWorld
    if (labelIndex < 0 || labelIndex >= w.labels.length) throw new Error('Invalid labelIndex')
    const l = w.labels[labelIndex]
    const sp = fromWorld(w, l)
    const cultId = String(sp.culture ?? cultures.defaultId())
    const cultDef = cultures.has(cultId) ? cultures.get(cultId as any) : null
    const gx = Math.max(0, Math.min(w.W - 1, Math.round(l.x)))
    const gy = Math.max(0, Math.min(w.H - 1, Math.round(l.y)))
    const ri = w.realm[gy * w.W + gx]
    const realmName = ri >= 0 && ri < w.realms.length ? placeName(w.realms[ri]) : ''
    return JSON.stringify({
      labelIndex,
      name: placeName(l),
      zh: l.zh ?? l.name,
      ja: l.ja ?? '',
      kind: l.kind,
      x: l.x,
      y: l.y,
      population: sp.population ?? 3000,
      cultureId: cultId,
      cultureName: cultDef ? t(cultDef.name) : cultId,
      realmName,
      settlementParams: {
        ...DEFAULT_SETTLEMENT,
        ...sp,
        culture: cultId,
        terrainSeed: '',
      },
    })
  },

  async buildWorldDisplayListBinary(styleId: StyleId, optsJSON: string, scale = 2, viewerMode = true): Promise<string> {
    if (!currentWorld) throw new Error('No world generated')
    const raw = optsJSON ? JSON.parse(optsJSON) : {}
    if (typeof raw.fontPreset === 'string' && raw.fontPreset) {
      setFontPreset(raw.fontPreset)
    }
    const opts: AtlasOpts = {
      labels: true,
      contours: true,
      graticule: true,
      hachures: !!raw.hachures,
      political: raw.political === 'realms' || raw.political === 'cultures' ? raw.political : undefined,
      areas: currentWorldEdits.areas,
      ...(raw.labels !== undefined ? { labels: !!raw.labels } : {}),
      ...(raw.contours !== undefined ? { contours: !!raw.contours } : {}),
      ...(raw.graticule !== undefined ? { graticule: !!raw.graticule } : {}),
    }
    const includeFurniture = raw.ornaments !== false
    const theme = themeById(styleId)
    const t0 = g.performance.now()
    const dl = await buildAtlasVector(currentWorld, currentRivers, styleId, opts, measurer, scale)
    const elapsedMs = Math.round(g.performance.now() - t0)
    if (viewerMode) {
      currentWorldDisplayList = dl
      currentSettlementDisplayList = null
      currentGrowDisplayList = null
    }
    const chromeRimPt = Math.round(marginOf(theme, 1.6))
    return encodeDisplayListBinary(
      dl,
      [Math.round(theme.paper[0]), Math.round(theme.paper[1]), Math.round(theme.paper[2])],
      elapsedMs,
      includeFurniture,
      viewerMode,
      chromeRimPt,
    )
  },

  async exportWorldSVG(styleId: StyleId, optsJSON: string, scale = 2): Promise<string> {
    if (!currentWorld) throw new Error('No world generated')
    const raw = optsJSON ? JSON.parse(optsJSON) : {}
    if (typeof raw.fontPreset === 'string' && raw.fontPreset) {
      setFontPreset(raw.fontPreset)
    }
    const opts: AtlasOpts = {
      labels: true,
      contours: true,
      graticule: true,
      hachures: !!raw.hachures,
      political: raw.political === 'realms' || raw.political === 'cultures' ? raw.political : undefined,
      areas: currentWorldEdits.areas,
      ...(raw.labels !== undefined ? { labels: !!raw.labels } : {}),
      ...(raw.contours !== undefined ? { contours: !!raw.contours } : {}),
      ...(raw.graticule !== undefined ? { graticule: !!raw.graticule } : {}),
    }
    const dl = await buildAtlasVector(currentWorld, currentRivers, styleId, opts, measurer, scale)
    return dl.toSVG()
  },

  generateSettlementJSON(paramsJSON: string): string {
    const input = paramsJSON ? JSON.parse(paramsJSON) : {}
    const params: SettlementParams = {
      ...DEFAULT_SETTLEMENT,
      culture: cultures.defaultId(),
      ...input,
    }
    const t0 = g.performance.now()
    const st = generateSettlement(params)
    const elapsedMs = Math.round(g.performance.now() - t0)
    currentSettlement = st
    currentSettlementView = st
    currentSettlementHistory = null
    currentSettlementRegions = defaultRegions(st)
    return JSON.stringify(summarizeSettlement(st, elapsedMs))
  },

  initSettlementHistoryJSON(): string {
    if (!currentSettlement) throw new Error('No settlement generated')
    if (!currentSettlementHistory) {
      currentSettlementHistory = generateHistory(currentSettlement.params, { lazy: false })
    }
    const maxPop = Math.max(60, currentSettlement.stats?.population ?? currentSettlement.params.population ?? 4000)
    return JSON.stringify({
      minPop: 30,
      maxPop,
      currentPop: currentSettlementView?.stats?.population ?? maxPop,
    })
  },

  seekSettlementHistoryJSON(pop: number): string {
    if (!currentSettlement) throw new Error('No settlement generated')
    if (!currentSettlementHistory) {
      currentSettlementHistory = generateHistory(currentSettlement.params, { lazy: false })
    }
    const t0 = g.performance.now()
    const snap = snapshot(currentSettlementHistory, Math.max(30, Math.round(pop)))
    currentSettlementView = snap
    const elapsedMs = Math.round(g.performance.now() - t0)
    return JSON.stringify(summarizeSettlement(snap, elapsedMs))
  },

  probeSettlementJSON(wx: number, wy: number): string {
    const st = currentSettlementView ?? currentSettlement
    if (!st) return JSON.stringify({ title: '', rows: [] })
    const desc = describeAt(st, [wx, wy], undefined)
    if (!desc) return JSON.stringify({ title: '', rows: [] })
    return JSON.stringify({
      title: t(desc.title),
      rows: desc.rows.map(([k, v]) => [t(k), t(v)]),
    })
  },

  resetSettlementRegionsJSON(): string {
    if (!currentSettlement) return '[]'
    currentSettlementRegions = defaultRegions(currentSettlement)
    return JSON.stringify(
      currentSettlementRegions.map((r) => ({
        id: r.id,
        name: r.name.en,
        zh: r.name.zh,
        ja: r.name.ja ?? '',
        at: r.at,
        poly: r.poly,
        size: r.size,
      })),
    )
  },

  addSettlementRegionJSON(wx: number, wy: number): string {
    if (!currentSettlement) return '[]'
    const r = Math.max(30, Math.round(Math.min(currentSettlement.width, currentSettlement.height) * 0.08))
    const poly: [number, number][] = []
    for (let k = 0; k < 6; k++) {
      const a = (k / 6) * Math.PI * 2
      poly.push([Math.round(wx + Math.cos(a) * r), Math.round(wy + Math.sin(a) * r)])
    }
    const idx = currentSettlementRegions.length + 1
    currentSettlementRegions.push({
      id: `sreg_${Date.now()}_${idx}`,
      name: { en: `District ${idx}`, zh: `片区 ${idx}`, ja: `地区 ${idx}` },
      at: [wx, wy],
      poly,
      size: r * r * 3,
    })
    return JSON.stringify(
      currentSettlementRegions.map((rg) => ({
        id: rg.id,
        name: rg.name.en,
        zh: rg.name.zh,
        ja: rg.name.ja ?? '',
        at: rg.at,
        poly: rg.poly,
        size: rg.size,
      })),
    )
  },

  updateSettlementRegionJSON(regionJSON: string): string {
    const incoming = JSON.parse(regionJSON)
    const idx = currentSettlementRegions.findIndex((r) => r.id === incoming.id)
    if (idx >= 0) {
      const cur = currentSettlementRegions[idx]
      currentSettlementRegions[idx] = {
        ...cur,
        name: {
          en: incoming.name ?? cur.name.en,
          zh: incoming.zh ?? cur.name.zh,
          ja: incoming.ja ?? cur.name.ja,
        },
        at: incoming.at ?? cur.at,
        poly: incoming.poly ?? cur.poly,
      }
    }
    return JSON.stringify(
      currentSettlementRegions.map((rg) => ({
        id: rg.id,
        name: rg.name.en,
        zh: rg.name.zh,
        ja: rg.name.ja ?? '',
        at: rg.at,
        poly: rg.poly,
        size: rg.size,
      })),
    )
  },

  deleteSettlementRegionJSON(id: string): string {
    currentSettlementRegions = currentSettlementRegions.filter((r) => r.id !== id)
    return JSON.stringify(
      currentSettlementRegions.map((rg) => ({
        id: rg.id,
        name: rg.name.en,
        zh: rg.name.zh,
        ja: rg.name.ja ?? '',
        at: rg.at,
        poly: rg.poly,
        size: rg.size,
      })),
    )
  },

  buildSettlementDisplayListBinary(styleId: string, optsJSON: string, viewerMode = true): string {
    const st = currentSettlementView ?? currentSettlement
    if (!st) throw new Error('No settlement generated')
    const raw = optsJSON ? JSON.parse(optsJSON) : {}
    const opts = {
      labels: true,
      contours: true,
      ornaments: false,
      view: raw.view ?? (raw.zoning ? 'zoning' : 'map'),
      hidden: Array.isArray(raw.hidden) ? raw.hidden : [],
      regions: currentSettlementRegions,
      lang: getCurrentLang,
      ...raw,
    }
    const theme = settleThemes.get(styleId)
    const t0 = g.performance.now()
    const dl = buildSettlementVector(st, styleId, opts, measurer)
    const elapsedMs = Math.round(g.performance.now() - t0)
    if (viewerMode) {
      currentSettlementDisplayList = dl
      currentWorldDisplayList = null
      currentGrowDisplayList = null
    }
    return encodeDisplayListBinary(dl, parseHexOrRgb(theme.paper), elapsedMs, true, viewerMode, 30)
  },

  exportSettlementSVG(styleId: string, optsJSON: string): string {
    const st = currentSettlementView ?? currentSettlement
    if (!st) throw new Error('No settlement generated')
    const raw = optsJSON ? JSON.parse(optsJSON) : {}
    const opts = {
      labels: true,
      contours: true,
      ornaments: true,
      view: raw.view ?? (raw.zoning ? 'zoning' : 'map'),
      hidden: Array.isArray(raw.hidden) ? raw.hidden : [],
      regions: currentSettlementRegions,
      ...raw,
    }
    const dl = buildSettlementVector(st, styleId, opts, measurer)
    return dl.toSVG()
  },

  // Village Growth Engine
  initGrowJSON(setupJSON: string): string {
    const input = setupJSON ? JSON.parse(setupJSON) : {}
    const horizon = Number(input.horizon) || 3000
    const gp: GrowParams = {
      seed: String(input.seed || 'aki'),
      culture: String(input.culture || (cultures.has('wa') ? 'wa' : cultures.defaultId())),
      river: input.flat ? false : input.river !== false,
      coast: input.flat ? false : !!input.coast,
      hills: input.flat ? false : !!input.hills,
      relief: input.flat ? 0 : Number.isFinite(Number(input.relief)) ? Number(input.relief) : 0.3,
      flat: !!input.flat,
      coastDir: null,
      riverDir: null,
      hillDir: null,
      size: [0, 0],
    } as any
    const t0 = g.performance.now()
    currentGrowHorizon = horizon
    let state = seedNatural(gp, horizon)
    let driver = newDriver()
    if (!input.flat) {
      for (let k = 0; k < 12; k++) {
        const r = advance(state, driver)
        state = r.state
        driver = r.driver
        if (r.failed && driver.fails >= 8) break
      }
    }
    currentGrowState = state
    currentGrowDriver = driver
    const elapsedMs = Math.round(g.performance.now() - t0)
    return JSON.stringify(summarizeGrow(state, driver, elapsedMs))
  },

  stepGrowJSON(steps = 10): string {
    if (!currentGrowState || !currentGrowDriver) throw new Error('Grow not initialized')
    const t0 = g.performance.now()
    let state = currentGrowState
    let driver = currentGrowDriver
    const n = Math.max(1, Math.min(200, Math.round(steps)))
    for (let k = 0; k < n; k++) {
      const r = advance(state, driver)
      state = r.state
      driver = r.driver
      if (r.failed && driver.fails >= 8) break
    }
    currentGrowState = state
    currentGrowDriver = driver
    const elapsedMs = Math.round(g.performance.now() - t0)
    return JSON.stringify(summarizeGrow(state, driver, elapsedMs))
  },

  rushGrowToHorizonJSON(maxSteps = 400): string {
    if (!currentGrowState || !currentGrowDriver) throw new Error('Grow not initialized')
    const t0 = g.performance.now()
    let state = currentGrowState
    let driver = currentGrowDriver
    const cap = Math.max(10, Math.min(1200, Math.round(maxSteps)))
    for (let k = 0; k < cap; k++) {
      const curPop = state.plan ? state.plan.pop : state.lots.filter((l) => l.state === 'built' && l.use === 'home').length * 5
      if (curPop >= currentGrowHorizon) break
      const r = advance(state, driver)
      state = r.state
      driver = r.driver
      if (r.failed && driver.fails >= 8) break
    }
    currentGrowState = state
    currentGrowDriver = driver
    const elapsedMs = Math.round(g.performance.now() - t0)
    return JSON.stringify(summarizeGrow(state, driver, elapsedMs))
  },

  setGrowHorizonJSON(horizon: number): string {
    if (!currentGrowState || !currentGrowDriver) throw new Error('Grow not initialized')
    currentGrowHorizon = Math.max(100, Math.min(20000, Math.round(horizon)))
    currentGrowDriver.fails = 0
    return JSON.stringify(summarizeGrow(currentGrowState, currentGrowDriver, 0))
  },

  growAddRoadJSON(ptsJSON: string, kind: string): string {
    if (!currentGrowState || !currentGrowDriver) throw new Error('Grow not initialized')
    const pts: [number, number][] = JSON.parse(ptsJSON)
    const res = addRoad(currentGrowState, pts, (kind || 'street') as GrowRoadKind)
    if ('error' in res) {
      return JSON.stringify({ ok: false, error: t(res.error), summary: summarizeGrow(currentGrowState, currentGrowDriver, 0) })
    }
    currentGrowState = res.state
    return JSON.stringify({ ok: true, summary: summarizeGrow(currentGrowState, currentGrowDriver, 0) })
  },

  growPlaceAtJSON(use: string, wx: number, wy: number): string {
    if (!currentGrowState || !currentGrowDriver) throw new Error('Grow not initialized')
    const res = placeAt(currentGrowState, { use: use || 'home', state: 'built' }, [wx, wy])
    if ('error' in res) {
      return JSON.stringify({ ok: false, error: t(res.error), summary: summarizeGrow(currentGrowState, currentGrowDriver, 0) })
    }
    currentGrowState = res.state
    return JSON.stringify({ ok: true, summary: summarizeGrow(currentGrowState, currentGrowDriver, 0) })
  },

  growPaintTerrainJSON(brush: string, wx: number, wy: number, radius: number): string {
    if (!currentGrowState || !currentGrowDriver) throw new Error('Grow not initialized')
    const res = paintTerrain(currentGrowState, {
      brush: (brush || 'raise') as GrowBrush,
      pts: [[wx, wy]],
      r: Math.max(10, Math.min(180, radius)),
    } as any)
    currentGrowState = res.state
    return JSON.stringify({ ok: true, summary: summarizeGrow(currentGrowState, currentGrowDriver, 0) })
  },

  growSelectAtJSON(wx: number, wy: number): string {
    if (!currentGrowState) return JSON.stringify({ kind: 'none', id: -1, title: '', rows: [] })
    const lot = lotAtPoint(currentGrowState, [wx, wy])
    if (lot) {
      const useLabel = localizedTriple(GROW_USE_LABELS[lot.use], lot.use)
      return JSON.stringify({
        kind: 'lot',
        id: lot.id,
        title: `${useLabel} #${lot.id}`,
        rows: [
          [t('用途'), useLabel],
          [t('来历'), lot.ref ? t('自动') : t('手动')],
          [t('面积'), `${Math.round(lot.area)} m²`],
        ],
      })
    }
    let bestRoad: any = null
    let bestD = 12
    for (const r of currentGrowState.roads) {
      const halfW = (ROAD_WIDTH[r.kind] ?? 6) * 0.5
      for (let i = 1; i < r.pts.length; i++) {
        const d = segDist([wx, wy], r.pts[i - 1], r.pts[i]).d - halfW
        if (d < bestD) {
          bestD = d
          bestRoad = r
        }
      }
    }
    if (bestRoad) {
      let len = 0
      for (let i = 1; i < bestRoad.pts.length; i++) {
        len += Math.hypot(bestRoad.pts[i][0] - bestRoad.pts[i - 1][0], bestRoad.pts[i][1] - bestRoad.pts[i - 1][1])
      }
      const rLabel = localizedTriple(GROW_ROAD_LABELS[bestRoad.kind], bestRoad.kind)
      return JSON.stringify({
        kind: 'road',
        id: bestRoad.id,
        title: `${rLabel} #${bestRoad.id}`,
        rows: [
          [t('等级'), rLabel],
          [t('来历'), bestRoad.id < WAY_ID ? t('手动') : t('自动')],
          [t('长度'), `${Math.round(len)} m`],
        ],
      })
    }
    return JSON.stringify({ kind: 'none', id: -1, title: '', rows: [] })
  },

  growRemoveLotJSON(lotId: number): string {
    if (!currentGrowState || !currentGrowDriver) throw new Error('Grow not initialized')
    currentGrowState = removeLot(currentGrowState, lotId)
    return JSON.stringify({ ok: true, summary: summarizeGrow(currentGrowState, currentGrowDriver, 0) })
  },

  growRemoveRoadJSON(roadId: number): string {
    if (!currentGrowState || !currentGrowDriver) throw new Error('Grow not initialized')
    const res = removeRoad(currentGrowState, roadId, { lots: false })
    if ('error' in res) {
      return JSON.stringify({ ok: false, error: t(res.error), summary: summarizeGrow(currentGrowState, currentGrowDriver, 0) })
    }
    currentGrowState = res.state
    return JSON.stringify({ ok: true, summary: summarizeGrow(currentGrowState, currentGrowDriver, 0) })
  },

  growRemoveAtJSON(wx: number, wy: number): string {
    if (!currentGrowState || !currentGrowDriver) throw new Error('Grow not initialized')
    const lot = lotAtPoint(currentGrowState, [wx, wy])
    if (lot) {
      currentGrowState = removeLot(currentGrowState, lot.id)
      return JSON.stringify({ ok: true, summary: summarizeGrow(currentGrowState, currentGrowDriver, 0) })
    }
    let bestRoad: any = null
    let bestD = 12
    for (const r of currentGrowState.roads) {
      const halfW = (ROAD_WIDTH[r.kind] ?? 6) * 0.5
      for (let i = 1; i < r.pts.length; i++) {
        const d = segDist([wx, wy], r.pts[i - 1], r.pts[i]).d - halfW
        if (d < bestD) {
          bestD = d
          bestRoad = r
        }
      }
    }
    if (bestRoad) {
      const res = removeRoad(currentGrowState, bestRoad.id, { lots: false })
      if ('error' in res) {
        return JSON.stringify({ ok: false, error: t(res.error), summary: summarizeGrow(currentGrowState, currentGrowDriver, 0) })
      }
      currentGrowState = res.state
      return JSON.stringify({ ok: true, summary: summarizeGrow(currentGrowState, currentGrowDriver, 0) })
    }
    return JSON.stringify({ ok: false, error: t('未命中地块或道路'), summary: summarizeGrow(currentGrowState, currentGrowDriver, 0) })
  },

  growExportStateJSON(): string {
    if (!currentGrowState || !currentGrowDriver) return '{}'
    return JSON.stringify({
      v: GROW_VERSION,
      horizon: currentGrowHorizon,
      state: currentGrowState,
      driver: currentGrowDriver,
    })
  },

  growImportStateJSON(json: string): string {
    const parsed = JSON.parse(json)
    if (!parsed?.state) {
      return JSON.stringify({ ok: false, error: 'Invalid grow state' })
    }
    checkState(parsed.state)
    currentGrowState = parsed.state
    currentGrowDriver = parsed.driver ?? newDriver()
    currentGrowHorizon = Number(parsed.horizon) || currentGrowHorizon
    return JSON.stringify({ ok: true, summary: summarizeGrow(currentGrowState!, currentGrowDriver!, 0) })
  },

  buildGrowDisplayListBinary(styleId: string, viewerMode = true): string {
    if (!currentGrowState) throw new Error('Grow not initialized')
    const theme = settleThemes.get(styleId)
    const cult = cultures.get(currentGrowState.terrain.culture)
    const fieldKind = cult.traits.paddy ? 'paddy' : 'crop'
    const t0 = g.performance.now()
    const st = toSettlement(currentGrowState, { fieldKind })
    const dl = buildSettlementVector(st, styleId, { labels: false, contours: true, lang: getCurrentLang }, measurer)
    const elapsedMs = Math.round(g.performance.now() - t0)
    if (viewerMode) {
      currentGrowSettlement = st
      currentGrowDisplayList = dl
      currentWorldDisplayList = null
      currentSettlementDisplayList = null
    }
    return encodeDisplayListBinary(dl, parseHexOrRgb(theme.paper), elapsedMs, true, viewerMode, 30)
  },

  // Dynamic 2D Viewport LOD: re-renders ONLY the visible frameBox slice from the retained vector DisplayList
  // at native Retina pixel resolution with Cartographer's fineK hairline scaling & minScale detail reveal.
  renderViewportDetailBinary(
    moduleName: string,
    boxW: number,
    boxH: number,
    dpr: number,
    ox: number,
    oy: number,
    k: number,
    skipBaseFills: boolean,
  ): string {
    const dl =
      moduleName === 'world'
        ? currentWorldDisplayList
        : moduleName === 'settlement'
          ? currentSettlementDisplayList
          : currentGrowDisplayList
    if (!dl) throw new Error('No retained DisplayList for module ' + moduleName)
    const t0 = g.performance.now()
    const pxW = Math.max(1, Math.round(boxW * dpr))
    const pxH = Math.max(1, Math.round(boxH * dpr))
    const bin = new BinaryCanvas2D(pxW, pxH, Math.max(1, boxW), Math.max(1, boxH), false)
    if (skipBaseFills && dl.segments.length > 1) {
      // Only skip the first map segment's base terrain fills (like VectorDisplayListRasterizer), preserving lakes, rivers, forests & cities!
      const origSegs = dl.segments
      const firstMapIdx = origSegs.findIndex((s) => s.space === 'map' && !s.furniture)
      if (firstMapIdx >= 0) {
        const filtered = origSegs.map((seg, idx) =>
          idx === firstMapIdx
            ? { ...seg, items: seg.items.filter((it) => it.k !== 'path' || !!it.stroke) }
            : seg,
        )
        ;(dl as any).segments = filtered
        try {
          dl.render(bin as unknown as CanvasRenderingContext2D, k * dpr, ox * dpr, oy * dpr, 'map', false, k)
        } finally {
          ;(dl as any).segments = origSegs
        }
      } else {
        dl.render(bin as unknown as CanvasRenderingContext2D, k * dpr, ox * dpr, oy * dpr, 'map', false, k)
      }
    } else {
      dl.render(bin as unknown as CanvasRenderingContext2D, k * dpr, ox * dpr, oy * dpr, 'map', false, k)
    }
    g.__storykitBinaryOps = bin.w.finish()
    g.__storykitBinaryStrings = bin.strings
    return JSON.stringify({
      elapsedMs: Math.round(g.performance.now() - t0),
      widthPx: pxW,
      heightPx: pxH,
      opsBytes: bin.w.pos,
      stringCount: bin.strings.length,
    })
  },

  // Dynamic 2D Labels + Cartographic Chrome (AtlasViewer parity, split into 2 tightly-cropped streams):
  // 1) Builds live chrome (paper rim, double frame, dynamic lat/lon degStep ticks, live scalebar, cartouche, compass, legend)
  // 2) Renders pure map-space labels (with 36pt overscan around frameBox for zero-edge-gap 120Hz GPU reprojection!)
  // 3) Renders pure stage-space chrome cropped tightly to frameBox + rimPt (cuts raster pixels by ~40%).
  renderViewportLabelsAndChromeBinary(
    moduleName: string,
    styleId: string,
    optsJSON: string,
    viewW: number,
    viewH: number,
    dpr: number,
    ox: number,
    oy: number,
    k: number,
    boxX: number,
    boxY: number,
    boxW: number,
    boxH: number,
    ornaments: boolean,
  ): string {
    const dl =
      moduleName === 'world'
        ? currentWorldDisplayList
        : moduleName === 'settlement'
          ? currentSettlementDisplayList
          : currentGrowDisplayList
    if (!dl) throw new Error('No retained DisplayList for module ' + moduleName)
    const t0 = g.performance.now()
    const box = { x: boxX, y: boxY, w: boxW, h: boxH }

    let chromeList: DisplayList | null = null
    let rimPt = 0
    if (moduleName === 'world' && currentWorld) {
      const theme = themeById(styleId as StyleId)
      rimPt = Math.round(marginOf(theme, 1.6) * chromeFit(viewW))
      chromeList = buildAtlasChrome(
        currentWorld,
        styleId as StyleId,
        dl,
        { x: ox, y: oy, k },
        measurer,
        viewW,
        viewH,
        box,
        null,
        ornaments,
      )
    } else if (moduleName === 'settlement') {
      const st = currentSettlementView ?? currentSettlement
      if (st) {
        const raw = optsJSON ? JSON.parse(optsJSON) : {}
        const opts = {
          labels: true,
          contours: true,
          view: raw.view ?? (raw.zoning ? 'zoning' : 'map'),
          hidden: Array.isArray(raw.hidden) ? raw.hidden : [],
          regions: currentSettlementRegions,
          lang: getCurrentLang,
          ...raw,
          ornaments,
        }
        rimPt = Math.round(30 * chromeFit(viewW))
        chromeList = buildSettlementChrome(st, styleId, opts, measurer, viewW, viewH, box, k, null)
      }
    } else if (moduleName === 'grow' && currentGrowSettlement) {
      rimPt = Math.round(30 * chromeFit(viewW))
      chromeList = buildSettlementChrome(
        currentGrowSettlement,
        styleId,
        { labels: false, contours: true, ornaments, lang: getCurrentLang },
        measurer,
        viewW,
        viewH,
        box,
        k,
        null,
      )
    }

    const keepOutList: [number, number, number, number][] = chromeList
      ? chromeList.keepOut.map((b) => [b[0], b[1], b[2], b[3]])
      : []

    // Also include interior chrome ornaments (title cartouche, compass rose, legend) so area labels
    // and progressive sub-labels automatically dodge them instead of sliding underneath.
    if (chromeList) {
      const midX = boxX + boxW * 0.5
      const midY = boxY + boxH * 0.5
      const quads: ([number, number, number, number] | null)[] = [null, null, null, null]
      const addQuad = (qi: number, b: [number, number, number, number]) => {
        const cur = quads[qi]
        if (!cur) quads[qi] = [b[0], b[1], b[2], b[3]]
        else {
          cur[0] = Math.min(cur[0], b[0])
          cur[1] = Math.min(cur[1], b[1])
          cur[2] = Math.max(cur[2], b[2])
          cur[3] = Math.max(cur[3], b[3])
        }
      }
      for (const seg of chromeList.segments) {
        for (const it of seg.items) {
          const b = it.bbox
          if (!b) continue
          const bw = b[2] - b[0]
          const bh = b[3] - b[1]
          if (bw <= 0 || bh <= 0) continue
          if (b[0] < boxX + 3 || b[1] < boxY + 3 || b[2] > boxX + boxW - 3 || b[3] > boxY + boxH - 3) continue
          if (bw > boxW * 0.65 || bh > boxH * 0.65) continue
          const cx = (b[0] + b[2]) * 0.5
          const cy = (b[1] + b[3]) * 0.5
          const qi = (cx >= midX ? 1 : 0) + (cy >= midY ? 2 : 0)
          addQuad(qi, b)
        }
      }
      for (const q of quads) {
        if (q) keepOutList.push([q[0] - 8, q[1] - 8, q[2] + 8, q[3] + 8])
      }
    }

    // 1. Dynamic labels stream (cropped to frameBox + 36pt overscan; Metal shader clips live frameBox & reprojects at 120Hz!)
    const padPt = 36
    const lRectX = boxX - padPt
    const lRectY = boxY - padPt
    const lRectW = boxW + padPt * 2
    const lRectH = boxH + padPt * 2
    const lPxW = Math.max(1, Math.round(lRectW * dpr))
    const lPxH = Math.max(1, Math.round(lRectH * dpr))
    const labelsBin = new BinaryCanvas2D(lPxW, lPxH, Math.max(1, lRectW), Math.max(1, lRectH), false)

    const kl = Math.max(dl.labelK * LABEL_SHRINK, Math.min(dl.labelK, k))
    const visLocal: [number, number, number, number] = [
      padPt * dpr,
      padPt * dpr,
      (padPt + boxW) * dpr,
      (padPt + boxH) * dpr,
    ]
    const keepOutLocal: [number, number, number, number][] = keepOutList.map((b) => [
      (b[0] - lRectX) * dpr,
      (b[1] - lRectY) * dpr,
      (b[2] - lRectX) * dpr,
      (b[3] - lRectY) * dpr,
    ])
    dl.renderLabels(
      labelsBin as unknown as CanvasRenderingContext2D,
      k * dpr,
      (ox - lRectX) * dpr,
      (oy - lRectY) * dpr,
      kl / k,
      visLocal,
      MIN_LABEL_PX * dpr,
      dpr,
      keepOutLocal,
    )

    // 2. Dynamic stage-fixed chrome stream (cropped tightly to outer paper rim around frameBox)
    const cPad = rimPt + 2
    const cRectX = boxX - cPad
    const cRectY = boxY - cPad
    const cRectW = boxW + cPad * 2
    const cRectH = boxH + cPad * 2
    const cPxW = Math.max(1, Math.round(cRectW * dpr))
    const cPxH = Math.max(1, Math.round(cRectH * dpr))
    const chromeBin = new BinaryCanvas2D(cPxW, cPxH, Math.max(1, cRectW), Math.max(1, cRectH), false)
    if (chromeList) {
      chromeList.render(chromeBin as unknown as CanvasRenderingContext2D, dpr, -cRectX * dpr, -cRectY * dpr)
    }

    g.__storykitLabelsOps = labelsBin.w.finish()
    g.__storykitLabelsStrings = labelsBin.strings
    g.__storykitChromeOps = chromeBin.w.finish()
    g.__storykitChromeStrings = chromeBin.strings

    return JSON.stringify({
      elapsedMs: Math.round(g.performance.now() - t0),
      rimPt,
      labelsWidthPx: lPxW,
      labelsHeightPx: lPxH,
      labelsRectPt: [lRectX, lRectY, lRectW, lRectH],
      chromeWidthPx: cPxW,
      chromeHeightPx: cPxH,
      chromeRectPt: [cRectX, cRectY, cRectW, cRectH],
    })
  },

  exportGrowSVG(styleId: string): string {
    if (!currentGrowState) throw new Error('Grow not initialized')
    const cult = cultures.get(currentGrowState.terrain.culture)
    const fieldKind = cult.traits.paddy ? 'paddy' : 'crop'
    const st = toSettlement(currentGrowState, { fieldKind })
    const dl = buildSettlementVector(st, styleId, { labels: false, contours: true }, measurer)
    return dl.toSVG()
  },

  buildAerialBundleJSON(): string {
    if (!currentWorld) throw new Error('World not generated')
    const w = currentWorld
    const t0 = g.performance.now()
    const relief = shoreRelief(w)
    const worldWithRelief = relief === w.elevation ? w : { ...w, elevation: relief }
    const mask = buildMaterialMask(worldWithRelief)
    const mask2 = buildDetailMask(w)
    const tex = physicalTexturePixels(worldWithRelief, 2)
    const colorU8 = new Uint8Array(tex.color.buffer, tex.color.byteOffset, tex.color.byteLength)

    // Rasterize smooth roads & rivers into a 2W × 2H RGBA8 texture:
    // R = road mask, G = major road flag, B = river water surface mask, A = valley carve depth (0..1 -> 0..0.18 km)
    const rw = tex.width
    const rh = tex.height
    const roadRiver = new Uint8Array(rw * rh * 4)
    const sx = (rw - 1) / Math.max(1, w.W - 1)
    const sy = (rh - 1) / Math.max(1, w.H - 1)

    const stampDisc = (cx: number, cy: number, rad: number, ch: number, val: number, soft: boolean) => {
      const r = Math.max(0.75, rad)
      const x0 = Math.max(0, Math.floor(cx - r - 1))
      const x1 = Math.min(rw - 1, Math.ceil(cx + r + 1))
      const y0 = Math.max(0, Math.floor(cy - r - 1))
      const y1 = Math.min(rh - 1, Math.ceil(cy + r + 1))
      for (let py = y0; py <= y1; py++) {
        const dy = py - cy
        for (let px = x0; px <= x1; px++) {
          const dx = px - cx
          const d = Math.hypot(dx, dy)
          if (d > r + 0.8) continue
          const f = soft ? Math.max(0, Math.min(1, 1 - d / (r + 0.5))) : Math.max(0, Math.min(1, (r + 0.6 - d) / 1.1))
          const v = Math.round(val * f * 255)
          const idx = (py * rw + px) * 4 + ch
          if (v > roadRiver[idx]) roadRiver[idx] = v
        }
      }
    }

    // Rivers: blue channel = water ribbon, alpha channel = valley carve
    for (const rv of currentRivers) {
      const pts = rv.pts
      if (!pts || pts.length < 2) continue
      const flows = rv.flows
      for (let i = 1; i < pts.length; i++) {
        const ax = pts[i - 1][0] * sx
        const ay = pts[i - 1][1] * sy
        const bx = pts[i][0] * sx
        const by = pts[i][1] * sy
        const fl = flows ? (flows[i] ?? flows[i - 1] ?? 40) : 40
        const wPx = Math.min(3.8, 0.75 + Math.log2(1 + Math.max(0, fl) * 0.04) * 0.42)
        const carveVal = Math.min(1.0, 0.25 + Math.log2(1 + Math.max(0, fl) * 0.05) * 0.14)
        const dist = Math.hypot(bx - ax, by - ay)
        const steps = Math.max(1, Math.ceil(dist * 1.4))
        for (let s = 0; s <= steps; s++) {
          const u = s / steps
          const px = ax + (bx - ax) * u
          const py = ay + (by - ay) * u
          stampDisc(px, py, wPx, 2, 1.0, false)
          stampDisc(px, py, wPx * 2.2, 3, carveVal, true)
        }
      }
    }

    // Roads: red channel = road density, green channel = highway/major weight
    for (const rd of w.roads ?? []) {
      const pts = rd.pts
      if (!pts || pts.length < 2) continue
      const isMajor = rd.kind === 'main' || rd.kind === 'imperial' || rd.kind === 'highway'
      const wPx = isMajor ? 1.55 : 1.05
      for (let i = 1; i < pts.length; i++) {
        const ax = pts[i - 1][0] * sx
        const ay = pts[i - 1][1] * sy
        const bx = pts[i][0] * sx
        const by = pts[i][1] * sy
        const dist = Math.hypot(bx - ax, by - ay)
        const steps = Math.max(1, Math.ceil(dist * 1.5))
        for (let s = 0; s <= steps; s++) {
          const u = s / steps
          const px = ax + (bx - ax) * u
          const py = ay + (by - ay) * u
          stampDisc(px, py, wPx, 0, 1.0, false)
          if (isMajor) stampDisc(px, py, wPx, 1, 1.0, false)
        }
      }
    }

    g.__storykitAerial = {
      relief,
      color: colorU8,
      mask,
      mask2,
      roadRiver,
    }

    const plainKit = {
      roof: 'gable',
      plan: 'organic',
      walls: ['#d8cbb0'],
      roofs: ['#a5553c'],
      landmark: 'spire',
      landmarkRoof: '',
      rampart: '#9c948a',
      size: [0.062, 0.05, 0.06],
    }

    const cities: any[] = []
    for (const l of w.labels) {
      if (!isSettlement(l)) continue
      const gx = Math.min(w.W - 1, Math.max(0, Math.round(l.x)))
      const gy = Math.min(w.H - 1, Math.max(0, Math.round(l.y)))
      const p = w.political
      const ci = p ? p.county[gy * w.W + gx] : -1
      const cultId = p && ci >= 0 && ci < p.counties.length ? p.cultures[p.counties[ci].culture]?.town : w.townCulture
      const kit = (cultId && townKits.has(cultId) ? townKits.get(cultId).mini : undefined) ?? plainKit
      cities.push({
        name: placeName(l),
        x: l.x,
        y: l.y,
        kind: l.kind,
        weight: l.weight ?? 3000,
        roof: kit.roof ?? 'gable',
        plan: kit.plan ?? 'organic',
        landmark: kit.landmark ?? 'spire',
        walls: kit.walls ?? plainKit.walls,
        roofs: kit.roofs ?? plainKit.roofs,
        landmarkRoof: kit.landmarkRoof ?? '',
        rampart: kit.rampart ?? plainKit.rampart,
        size: kit.size ?? plainKit.size,
      })
    }

    return JSON.stringify({
      W: w.W,
      H: w.H,
      colorW: rw,
      colorH: rh,
      kmPerCell: w.kmPerCell || 10,
      seed: w.params.seed,
      elapsedMs: Math.round(g.performance.now() - t0),
      cities,
    })
  },

  buildHoloFieldsJSON(): string {
    if (!currentWorld) throw new Error('World not generated')
    const t0 = g.performance.now()
    const hf = holoFields(currentWorld)
    g.__storykitHolo = {
      ground: hf.ground,
      landBlur: hf.landBlur,
      near: hf.near,
    }
    const masses = hf.masses
      .map((m, id) => ({ id, cells: m.cells, x: m.x, y: m.y, peak: m.peak, peakX: m.peakX, peakY: m.peakY }))
      .sort((a, b) => b.cells - a.cells)
      .slice(0, 32)

    const labels: { name: string; kind: string; gx: number; gy: number; elevKm: number; importance: number }[] = []
    for (const l of currentWorld.labels) {
      if (l.kind === 'capital' || l.kind === 'city' || l.kind === 'peak' || l.kind === 'realm') {
        const ix = Math.max(0, Math.min(hf.W - 1, Math.round(l.x)))
        const iy = Math.max(0, Math.min(hf.H - 1, Math.round(l.y)))
        labels.push({
          name: placeName(l),
          kind: l.kind,
          gx: l.x,
          gy: l.y,
          elevKm: Math.max(0, hf.ground[iy * hf.W + ix]),
          importance: l.kind === 'capital' ? 10 : l.kind === 'city' ? 6 : l.kind === 'peak' ? 5 : 4,
        })
      }
    }
    labels.sort((a, b) => b.importance - a.importance)

    return JSON.stringify({
      W: hf.W,
      H: hf.H,
      peak: hf.peak,
      massCount: hf.masses.length,
      masses,
      labels: labels.slice(0, 28),
      palettes: HOLO_PALETTES.map((p) => ({
        id: p.id,
        name: p.name,
        bg: p.bg,
        grid: p.grid,
        sea: p.sea,
        land: p.land,
        accent: p.accent,
        text: p.text,
        fill: [p.fill[0], p.fill[1]],
        glow: p.glow,
      })),
      elapsedMs: Math.round(g.performance.now() - t0),
    })
  },

  buildTown3DJSON(groundStyleId?: string): string {
    const st = currentSettlement
    if (!st) throw new Error('Settlement not generated')
    const life = currentSettlementHistory?.life ?? new Map()
    const town = buildTown(st, life, groundStyleId)

    // Merge chunk buffers into contiguous typed arrays for zero-copy Swift extraction
    let totalVerts = 0
    for (const c of town.chunks) totalVerts += (c.pos.length / 3) | 0
    const bPos = new Float32Array(totalVerts * 3)
    const bNrm = new Int8Array(totalVerts * 4)
    const bCol = new Uint8Array(totalVerts * 4)
    const bUv = new Float32Array(totalVerts * 3)
    const bLife = new Float32Array(totalVerts * 3)
    let vOff = 0
    for (const c of town.chunks) {
      const nv = (c.pos.length / 3) | 0
      bPos.set(c.pos, vOff * 3)
      bNrm.set(c.nrm, vOff * 4)
      bCol.set(c.col, vOff * 4)
      bUv.set(c.uv, vOff * 3)
      bLife.set(c.life, vOff * 3)
      vOff += nv
    }

    // Merge tall trees + low plants into unified instanced buffers
    const nTall = town.trees.trees.count
    const nLow = town.trees.low.count
    const nTrees = nTall + nLow
    const treeInst = new Float32Array(nTrees * 6)
    const treeAttr = new Uint8Array(nTrees * 12)
    if (nTall > 0) {
      treeInst.set(town.trees.trees.inst.subarray(0, nTall * 6), 0)
      treeAttr.set(town.trees.trees.attr.subarray(0, nTall * 12), 0)
    }
    if (nLow > 0) {
      treeInst.set(town.trees.low.inst.subarray(0, nLow * 6), nTall * 6)
      treeAttr.set(town.trees.low.attr.subarray(0, nLow * 12), nTall * 12)
    }

    g.__storykitTown3D = {
      bPos,
      bNrm,
      bCol,
      bUv,
      bLife,
      tPos: town.terrain.pos,
      tNrm: town.terrain.nrm,
      tNrm2: town.terrain.nrm2,
      tCarve: town.terrain.carve,
      tIdx: town.terrain.idx,
      tWet: town.terrain.wet,
      tRim: town.terrain.rim,
      treeInst,
      treeAttr,
    }

    const labels: { name: string; kind: string; x: number; z: number }[] = []
    const rawLabels = [...(st.labels ?? [])]
      .filter((l: any) => l && (l.kind === 'district' || l.kind === 'landmark'))
      .sort((a: any, b: any) => (b.weight ?? 0) - (a.weight ?? 0))
    for (const l of rawLabels) {
      const textObj = (l as any).text
      const txt =
        (textObj && typeof textObj === 'object'
          ? (textObj[getCurrentLang] ?? textObj.zh ?? textObj.en ?? textObj.ja)
          : null) ?? placeName(l as any)
      if (!txt) continue
      labels.push({
        name: String(txt),
        kind: (l as any).kind ?? 'district',
        x: (l as any).p?.[0] ?? (l as any).x ?? st.width * 0.5,
        z: (l as any).p?.[1] ?? (l as any).y ?? st.height * 0.5,
      })
    }

    const curPop = (currentSettlementView ?? st).stats?.population ?? st.stats?.population ?? st.params.population
    const maxPop = st.stats?.population ?? st.params.population
    const kit = townKits.get(st.params.culture)

    return JSON.stringify({
      width: st.width,
      height: st.height,
      culture: st.params.culture,
      storey: kit.storey,
      coreColor: kit.core.col.map((v: number) => Math.pow(v / 255, 2.2)),
      coreCourse: kit.core.course ?? [0, 0],
      population: curPop,
      maxPopulation: maxPop,
      buildingVerts: totalVerts,
      terrainVerts: (town.terrain.pos.length / 3) | 0,
      terrainIndices: town.terrain.idx.length,
      waterIndices: town.terrain.wet.length,
      rimVerts: (town.terrain.rim.length / 3) | 0,
      treeCount: nTrees,
      tris: town.tris,
      buildMs: Math.round(town.ms),
      labels: labels.slice(0, 28),
    })
  },

  buildTown3DGroundBinary(styleId: string): string {
    const st = currentSettlementView ?? currentSettlement
    if (!st) throw new Error('Settlement not generated')
    const theme = settleThemes.get(styleId)
    const t0 = g.performance.now()
    const gv = buildGroundVector(st, styleId, measurer)
    const elapsedMs = Math.round(g.performance.now() - t0)
    return encodeDisplayListBinary(gv.color, parseHexOrRgb(theme.paper), elapsedMs, false)
  },

  releaseTransientBuffers() {
    g.__storykitBinaryOps = null
    g.__storykitBinaryStrings = null
    g.__storykitLabelsOps = null
    g.__storykitLabelsStrings = null
    g.__storykitChromeOps = null
    g.__storykitChromeStrings = null
    g.__storykitTown3D = null
    g.__storykitHolo = null
    g.__storykitAerial = null
  },

  releaseCaches() {
    g.__storykitBinaryOps = null
    g.__storykitBinaryStrings = null
    g.__storykitLabelsOps = null
    g.__storykitLabelsStrings = null
    g.__storykitChromeOps = null
    g.__storykitChromeStrings = null
    g.__storykitTerrainEdit = null
    g.__storykitTown3D = null
    g.__storykitHolo = null
    g.__storykitAerial = null
    currentWorldDisplayList = null
    currentSettlementDisplayList = null
    currentGrowDisplayList = null
    currentGrowSettlement = null
  },
}

g.StoryKitKernel = StoryKitKernel
export default StoryKitKernel
