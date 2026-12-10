// The web runtime for .glow sprites: glow.wasm (the format's own core, see src/glow/) and a
// player around it that draws on the GPU when there is one and on the CPU when there is not.
//
//   const engine = await loadEngine("/glow.wasm");
//   const sprite = new Sprite(engine, bytesOfTheFile);
//   canvas.width = sprite.width; canvas.height = sprite.height;
//   sprite.draw(canvas.getContext("2d"), performance.now());
//
// The two renderers draw the same picture. The core decides what a frame is — which splats, with
// which colours, how far along each transition — and hands that over as a list of instances
// (render.zig, `instances`). Only how a splat becomes pixels exists twice: in `stampFor` and
// `resolve` there, and in the shaders here. Change one and change the other; a page that draws
// one sprite with both and compares them is the test.

const INSTANCE_FLOATS = 24;
const RADII_N = 128;

/// Fetch and start the engine. One is enough for a page.
export async function loadEngine(url) {
  const response = await fetch(url);
  if (!response.ok) throw new Error(`glow: engine not found (${response.status})`);
  const { instance } = await WebAssembly.instantiate(await response.arrayBuffer(), {});
  return instance.exports;
}

// ---- the GPU renderer ------------------------------------------------------------------------
//
// One WebGL2 context for the whole page, on a canvas that is never shown: a sprite is drawn
// there and copied to the 2D canvas it belongs on. A context per sprite would run into the
// browser's limit on contexts after a dozen, and pay for its shaders each time one appeared.
//
// Two passes. Every splat is a quad added into two half-float layers (body: colour × its count
// in the average, and that count; light: colour, and coverage), which is what makes the result
// independent of the order of the cells.
// Then one triangle resolves the layers into the picture.

const SPLAT_VERTEX = `#version 300 es
precision highp float;
layout(location = 0) in vec4 aCell;   // cell x, cell y, shape a, shape b
layout(location = 1) in vec4 aBody;   // rgb * weight, weight
layout(location = 2) in vec4 aLight;  // rgb, morph
layout(location = 3) in vec4 aGeomA;  // size, stretch, rotation (degrees), core
layout(location = 4) in vec4 aGeomB;  // power, hole, dx, dy
layout(location = 5) in vec4 aReach;  // reach in cells, coverage
uniform vec2 uSize;                   // the picture, in pixels
uniform float uScale;                 // pixels per cell
out vec2 vLocal;                      // pixels from the splat's centre, y down
flat out vec4 vBody;
flat out vec3 vLight;
flat out vec4 vShape;                 // shape a, shape b, morph, core
flat out vec4 vRadii;                 // rx, ry, cos, sin
flat out vec3 vFall;                  // power, hole, coverage
void main() {
  vec2 corner = vec2(float(gl_VertexID & 1), float(gl_VertexID >> 1)) * 2.0 - 1.0;
  vec2 centre = (aCell.xy + 0.5 + aGeomB.zw) * uScale;
  vLocal = corner * (aReach.x * uScale + 1.5);
  vec2 pixel = centre + vLocal;
  gl_Position = vec4(pixel.x / uSize.x * 2.0 - 1.0, 1.0 - pixel.y / uSize.y * 2.0, 0.0, 1.0);
  float turn = radians(aGeomA.z);
  vBody = aBody;
  vLight = aLight.rgb;
  vShape = vec4(aCell.zw, aLight.w, aGeomA.w);
  vRadii = vec4(aGeomA.x * uScale, aGeomA.x * aGeomA.y * uScale, cos(turn), sin(turn));
  vFall = vec3(aGeomB.xy, aReach.y);
}`;

const SPLAT_FRAGMENT = `#version 300 es
precision highp float;
uniform highp sampler2D uShapes;      // one row of radii per shape
in vec2 vLocal;
flat in vec4 vBody;
flat in vec3 vLight;
flat in vec4 vShape;
flat in vec4 vRadii;
flat in vec3 vFall;
layout(location = 0) out vec4 oBody;
layout(location = 1) out vec4 oLight;
const float TAU = 6.283185307179586;
const int RADII_N = ${RADII_N};

float radiusAt(int i) {
  float a = texelFetch(uShapes, ivec2(i, int(vShape.x)), 0).r;
  float b = texelFetch(uShapes, ivec2(i, int(vShape.y)), 0).r;
  return max(mix(a, b, vShape.z), 0.02);
}

void main() {
  float rx = vRadii.x, ry = vRadii.y;
  float u = (vLocal.x * vRadii.z + vLocal.y * vRadii.w) / rx;
  float v = (-vLocal.x * vRadii.w + vLocal.y * vRadii.z) / ry;
  float len = length(vec2(u, v));
  float d = 0.0;
  float rad = radiusAt(0);
  if (len > 1e-6) {
    float angle = atan(v, u);
    if (angle < 0.0) angle += TAU;
    float fi = angle * float(RADII_N) / TAU;
    float base = floor(fi);
    int lo = int(base) % RADII_N;
    rad = mix(radiusAt(lo), radiusAt((lo + 1) % RADII_N), fi - base);
    d = len / rad;
  }
  // One pixel in units of the outline radius: the narrowest edge the profile is allowed.
  float pixel = 1.0 / max(rad * min(rx, ry), 0.5);
  float halfEdge = min(pixel, 1.0) * 0.5;
  float edge = 1.0 + halfEdge;
  if (d >= edge) discard;
  float power = vFall.x, hole = vFall.y;
  float core = min(vShape.w, 1.0 - halfEdge);
  float value = 1.0;
  if (d > core) value = pow(1.0 - (d - core) / (edge - core), power);
  if (hole > 0.0 && d < hole) value *= pow(d / hole, 2.0 * power);
  oBody = vBody * value;
  // The light layer's spare channel carries coverage, which the body layer's weights are not.
  oLight = vec4(vLight * value, vFall.z * value);
}`;

const RESOLVE_VERTEX = `#version 300 es
void main() {
  gl_Position = vec4(float((gl_VertexID & 1) * 4 - 1), float((gl_VertexID >> 1) * 4 - 1), 0.0, 1.0);
}`;

const RESOLVE_FRAGMENT = `#version 300 es
precision highp float;
uniform highp sampler2D uBody;
uniform highp sampler2D uLight;
uniform vec3 uBackground;             // linear light
uniform float uBloom;
uniform float uScanlines;
uniform float uScale;
uniform float uHeight;
out vec4 oColor;

vec3 encode(vec3 c) {
  return mix(c * 12.92, 1.055 * pow(c, vec3(1.0 / 2.4)) - 0.055, step(vec3(0.0031308), c));
}

void main() {
  ivec2 at = ivec2(gl_FragCoord.xy);
  vec4 body = texelFetch(uBody, at, 0);
  vec4 light = texelFetch(uLight, at, 0);
  vec3 c = light.rgb;
  float cover = min(light.a, 1.0);
  if (body.a > 1e-6) c += body.rgb * (cover / body.a);
  c += uBackground * (1.0 - cover);
  // Light past full brightness spills into the other channels: a hot core goes white.
  float over = max(c.r - 1.0, 0.0) + max(c.g - 1.0, 0.0) + max(c.b - 1.0, 0.0);
  if (over > 0.0) c = min(c, 1.0) + over * uBloom;
  float line = 1.0;
  if (uScanlines > 0.0) {
    float row = uHeight - gl_FragCoord.y - 0.5;  // from the top, as the picture is read
    float phase = (mod(row, uScale) + 0.5) / uScale;
    line = 1.0 - uScanlines * (0.5 + 0.5 * cos(6.283185307179586 * phase));
  }
  oColor = vec4(encode(clamp(c * line, 0.0, 1.0)), 1.0);
}`;

class Gpu {
  /// Null when this browser cannot do it: no WebGL2, or no float render targets. With
  /// `software` false, also when WebGL would be emulated on the CPU, where the engine's own
  /// renderer is the faster of the two.
  static create(software) {
    const canvas = document.createElement("canvas");
    const gl = canvas.getContext("webgl2", {
      alpha: true,
      antialias: false,
      depth: false,
      stencil: false,
      failIfMajorPerformanceCaveat: !software,
    });
    if (!gl) return null;
    // Browsers do not all count their software rasteriser as a caveat (a headless Chrome does
    // not), so it is also recognised by name.
    if (!software) {
      const info = gl.getExtension("WEBGL_debug_renderer_info");
      const name = gl.getParameter(info ? info.UNMASKED_RENDERER_WEBGL : gl.RENDERER);
      if (/swiftshader|llvmpipe|softpipe|software/i.test(String(name))) return null;
    }
    // Either extension makes the half-float layers renderable, and blendable.
    if (!gl.getExtension("EXT_color_buffer_float") && !gl.getExtension("EXT_color_buffer_half_float")) return null;
    try {
      return new Gpu(canvas, gl);
    } catch (error) {
      return null;
    }
  }

  lost = false;
  #gl;
  #splat;
  #resolve;
  #quads;
  #instances;
  #shapes;
  #shapeRows = 0;
  #layers = null;
  #body = null;
  #light = null;

  constructor(canvas, gl) {
    this.canvas = canvas;
    this.#gl = gl;
    // A lost context does not come back for this page: every sprite goes to the CPU from then on.
    canvas.addEventListener("webglcontextlost", () => { this.lost = true; });

    this.#splat = this.#program(SPLAT_VERTEX, SPLAT_FRAGMENT, ["uSize", "uScale", "uShapes"]);
    this.#resolve = this.#program(RESOLVE_VERTEX, RESOLVE_FRAGMENT, ["uBody", "uLight", "uBackground", "uBloom", "uScanlines", "uScale", "uHeight"]);

    this.#quads = gl.createVertexArray();
    this.#instances = gl.createBuffer();
    gl.bindVertexArray(this.#quads);
    gl.bindBuffer(gl.ARRAY_BUFFER, this.#instances);
    for (let i = 0; i < INSTANCE_FLOATS / 4; i++) {
      gl.enableVertexAttribArray(i);
      gl.vertexAttribPointer(i, 4, gl.FLOAT, false, INSTANCE_FLOATS * 4, i * 16);
      gl.vertexAttribDivisor(i, 1);
    }
    gl.bindVertexArray(null);

    this.#shapes = gl.createTexture();
    gl.bindTexture(gl.TEXTURE_2D, this.#shapes);
    this.#nearest();
    this.#room(64, 64);
  }

  /// Draw one frame into the bottom-left `width` × `height` pixels of the canvas.
  render({ instances, count, radii, shapeCount, finish, scale, width, height }) {
    const gl = this.#gl;
    this.#room(width, height);

    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, this.#shapes);
    if (shapeCount > this.#shapeRows) {
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.R32F, RADII_N, shapeCount, 0, gl.RED, gl.FLOAT, radii);
      this.#shapeRows = shapeCount;
    } else {
      gl.texSubImage2D(gl.TEXTURE_2D, 0, 0, 0, RADII_N, shapeCount, gl.RED, gl.FLOAT, radii);
    }

    gl.bindFramebuffer(gl.FRAMEBUFFER, this.#layers);
    gl.viewport(0, 0, width, height);
    gl.scissor(0, 0, width, height);
    gl.enable(gl.SCISSOR_TEST);
    gl.clearColor(0, 0, 0, 0);
    gl.clear(gl.COLOR_BUFFER_BIT);
    if (count > 0) {
      gl.enable(gl.BLEND);
      gl.blendFunc(gl.ONE, gl.ONE);
      gl.useProgram(this.#splat.program);
      gl.uniform2f(this.#splat.uSize, width, height);
      gl.uniform1f(this.#splat.uScale, scale);
      gl.uniform1i(this.#splat.uShapes, 0);
      gl.bindVertexArray(this.#quads);
      gl.bindBuffer(gl.ARRAY_BUFFER, this.#instances);
      gl.bufferData(gl.ARRAY_BUFFER, instances, gl.DYNAMIC_DRAW);
      gl.drawArraysInstanced(gl.TRIANGLE_STRIP, 0, 4, count);
      gl.bindVertexArray(null);
      gl.disable(gl.BLEND);
    }

    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    gl.useProgram(this.#resolve.program);
    gl.bindTexture(gl.TEXTURE_2D, this.#body);
    gl.activeTexture(gl.TEXTURE1);
    gl.bindTexture(gl.TEXTURE_2D, this.#light);
    gl.uniform1i(this.#resolve.uBody, 0);
    gl.uniform1i(this.#resolve.uLight, 1);
    gl.uniform3f(this.#resolve.uBackground, finish[0], finish[1], finish[2]);
    gl.uniform1f(this.#resolve.uBloom, finish[3]);
    gl.uniform1f(this.#resolve.uScanlines, finish[4]);
    gl.uniform1f(this.#resolve.uScale, scale);
    gl.uniform1f(this.#resolve.uHeight, height);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
    gl.disable(gl.SCISSOR_TEST);
    if (this.lost || gl.isContextLost()) throw new Error("glow: the GPU context was lost");
  }

  // The canvas and its two layers only ever grow, to the largest sprite seen.
  #room(width, height) {
    const gl = this.#gl;
    const canvas = this.canvas;
    if (this.#layers && canvas.width >= width && canvas.height >= height) return;
    canvas.width = Math.max(canvas.width, width);
    canvas.height = Math.max(canvas.height, height);

    if (this.#layers) {
      gl.deleteFramebuffer(this.#layers);
      gl.deleteTexture(this.#body);
      gl.deleteTexture(this.#light);
    }
    this.#layers = gl.createFramebuffer();
    gl.bindFramebuffer(gl.FRAMEBUFFER, this.#layers);
    [this.#body, this.#light] = [gl.COLOR_ATTACHMENT0, gl.COLOR_ATTACHMENT1].map((attachment) => {
      const texture = gl.createTexture();
      gl.bindTexture(gl.TEXTURE_2D, texture);
      gl.texStorage2D(gl.TEXTURE_2D, 1, gl.RGBA16F, canvas.width, canvas.height);
      this.#nearest();
      gl.framebufferTexture2D(gl.FRAMEBUFFER, attachment, gl.TEXTURE_2D, texture, 0);
      return texture;
    });
    gl.drawBuffers([gl.COLOR_ATTACHMENT0, gl.COLOR_ATTACHMENT1]);
    const complete = gl.checkFramebufferStatus(gl.FRAMEBUFFER) === gl.FRAMEBUFFER_COMPLETE;
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    if (!complete) throw new Error("glow: this GPU cannot render to half-float layers");
  }

  #nearest() {
    const gl = this.#gl;
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
  }

  #program(vertexSource, fragmentSource, uniforms) {
    const gl = this.#gl;
    const program = gl.createProgram();
    for (const [type, source] of [[gl.VERTEX_SHADER, vertexSource], [gl.FRAGMENT_SHADER, fragmentSource]]) {
      const shader = gl.createShader(type);
      gl.shaderSource(shader, source);
      gl.compileShader(shader);
      gl.attachShader(program, shader);
    }
    gl.linkProgram(program);
    if (!gl.getProgramParameter(program, gl.LINK_STATUS)) {
      throw new Error(`glow: shader: ${gl.getProgramInfoLog(program)}`);
    }
    const found = { program };
    for (const name of uniforms) found[name] = gl.getUniformLocation(program, name);
    return found;
  }
}

// The shared renderer for each of the two things that can be asked of it, made on first use.
// Null is an answer and is kept: a page does not gain a GPU by asking again.
const shared = new Map();

function sharedGpu(software) {
  if (!shared.has(software)) {
    // A real GPU serves both; an emulated one only those who asked for it by name.
    const real = software && shared.get(false);
    shared.set(software, real || Gpu.create(software));
  }
  const gpu = shared.get(software);
  return gpu && !gpu.lost ? gpu : null;
}

/// Whether sprites left to choose ("auto") are drawn on the GPU: for a page that would ask for
/// larger pictures when they cost it nothing.
export function gpuAvailable() {
  return sharedGpu(false) !== null;
}

// ---- a sprite --------------------------------------------------------------------------------

export class Sprite {
  /// Which renderer drew the last frame: "gpu" or "cpu".
  renderer = null;

  #engine;
  #handle;
  #scale;
  #choice;
  #radii = null;
  #shapeCount = 0;
  #finish = null;
  #instances = 0;
  #capacity = 0;
  #pixels = 0;

  /// `bytes`: the file, a Uint8Array. Throws when it is not a sprite.
  ///
  /// `maxSide`: the longest side of the picture in pixels; the sprite takes the largest whole
  /// number of pixels per cell that fits.
  ///
  /// `renderer`: "auto" (the GPU when the browser has a real one, else the CPU), "cpu", or
  /// "gpu" (WebGL2 whatever is behind it; drawing throws when there is none).
  constructor(engine, bytes, { maxSide = 256, renderer = "auto" } = {}) {
    const input = engine.glow_alloc(bytes.length);
    if (!input) throw new Error("glow: out of memory");
    new Uint8Array(engine.memory.buffer, input, bytes.length).set(bytes);
    const handle = engine.glow_load(input, bytes.length);
    engine.glow_dealloc(input, bytes.length);
    if (!handle) throw new Error("glow: not a sprite");
    this.#engine = engine;
    this.#handle = handle;
    this.#choice = renderer;

    // Width and height at one pixel per cell are the sprite's size in cells, margin included.
    const cells = Math.max(engine.glow_width(handle, 1), engine.glow_height(handle, 1));
    this.#scale = Math.max(1, Math.min(64, Math.floor(maxSide / cells)));
    this.width = engine.glow_width(handle, this.#scale);
    this.height = engine.glow_height(handle, this.#scale);
    /// False when nothing changes over time: one draw is enough.
    this.animated = Boolean(engine.glow_is_animated(handle));
    /// The colour the picture is drawn on, to continue around it.
    this.background = `#${engine.glow_background(handle).toString(16).padStart(6, "0")}`;
  }

  /// Draw the sprite as it is at `timeMs` onto a 2D context of `width` × `height` pixels.
  draw(context, timeMs) {
    if (this.#choice !== "cpu" && this.#drawOnGpu(context, timeMs)) {
      this.renderer = "gpu";
      return;
    }
    if (this.#choice === "gpu") throw new Error("glow: no GPU renderer in this browser");
    this.#drawOnCpu(context, timeMs);
    this.renderer = "cpu";
  }

  /// Give the engine its memory back. The sprite cannot be drawn afterwards.
  free() {
    const engine = this.#engine;
    if (!engine) return;
    if (this.#instances) engine.glow_dealloc(this.#instances, this.#capacity * INSTANCE_FLOATS * 4);
    if (this.#pixels) engine.glow_dealloc(this.#pixels, this.width * this.height * 4);
    engine.glow_free(this.#handle);
    this.#engine = null;
  }

  // False when the GPU is not to be had, now or any more: the caller then draws on the CPU.
  #drawOnGpu(context, timeMs) {
    const engine = this.#engine;
    const gpu = sharedGpu(this.#choice === "gpu");
    if (!gpu || !this.#prepareForGpu()) return false;
    try {
      const count = engine.glow_instances(this.#handle, timeMs, this.#instances, this.#capacity);
      gpu.render({
        // A fresh view each time: the engine's memory moves when it grows.
        instances: new Float32Array(engine.memory.buffer, this.#instances, count * INSTANCE_FLOATS),
        count,
        radii: this.#radii,
        shapeCount: this.#shapeCount,
        finish: this.#finish,
        scale: this.#scale,
        width: this.width,
        height: this.height,
      });
      context.drawImage(gpu.canvas, 0, gpu.canvas.height - this.height, this.width, this.height, 0, 0, this.width, this.height);
      return true;
    } catch (error) {
      // Whatever went wrong there, it is not asked again: one failure per page, not per frame.
      gpu.lost = true;
      if (this.#choice === "gpu") throw error;
      return false;
    }
  }

  // What the GPU needs of this sprite that does not change: read once, on its first GPU frame.
  #prepareForGpu() {
    if (this.#radii) return true;
    const engine = this.#engine;
    // An engine built for another layout than these shaders read is drawn by the engine itself.
    if (engine.glow_instance_floats?.() !== INSTANCE_FLOATS || engine.glow_radii_n() !== RADII_N) return false;

    const shapeCount = engine.glow_shape_count(this.#handle);
    const floats = Math.max(shapeCount * RADII_N, 5);
    const scratch = engine.glow_alloc(floats * 4);
    if (!scratch) return false;
    engine.glow_shape_radii(this.#handle, scratch, shapeCount);
    const radii = new Float32Array(engine.memory.buffer, scratch, shapeCount * RADII_N).slice();
    engine.glow_finish(this.#handle, scratch);
    const finish = new Float32Array(engine.memory.buffer, scratch, 5).slice();
    engine.glow_dealloc(scratch, floats * 4);

    const capacity = engine.glow_cells_wide(this.#handle) * engine.glow_cells_high(this.#handle);
    const instances = engine.glow_alloc(capacity * INSTANCE_FLOATS * 4);
    if (!instances) return false;
    this.#instances = instances;
    this.#capacity = capacity;
    this.#shapeCount = shapeCount;
    this.#finish = finish;
    this.#radii = radii;
    return true;
  }

  #drawOnCpu(context, timeMs) {
    const engine = this.#engine;
    const length = this.width * this.height * 4;
    if (!this.#pixels) {
      this.#pixels = engine.glow_alloc(length);
      if (!this.#pixels) throw new Error("glow: out of memory");
    }
    const status = engine.glow_render(this.#handle, timeMs, this.#scale, 0, this.#pixels, length);
    if (status !== 0) throw new Error(`glow: render failed (${status})`);
    const view = new Uint8ClampedArray(engine.memory.buffer, this.#pixels, length);
    context.putImageData(new ImageData(view, this.width, this.height), 0, 0);
  }
}
