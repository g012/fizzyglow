/* fizzyglow runtime: load and render .glow sprites. Link libglow.a (zig build lib). */
#ifndef GLOW_H
#define GLOW_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct glow_sprite glow_sprite;

enum {
    GLOW_SOLID = 0,         /* over the file's background colour, alpha 255 */
    GLOW_PREMULTIPLIED = 1, /* glow is additive: blend with (ONE, ONE_MINUS_SRC_ALPHA) */
    GLOW_STRAIGHT = 2       /* ordinary alpha, for image files */
};

/* Parse a .glow file. NULL when the bytes are not one. */
glow_sprite *glow_load(const uint8_t *bytes, size_t len);
void glow_free(glow_sprite *sprite);

/* The scale the file suggests, in pixels per cell. */
uint32_t glow_default_scale(const glow_sprite *sprite);
/* Pixel size of a render at `scale` pixels per cell, glow margin included. */
uint32_t glow_width(const glow_sprite *sprite, uint32_t scale);
uint32_t glow_height(const glow_sprite *sprite, uint32_t scale);
/* Offset of the sprite's own top-left cell inside a render, in pixels. */
uint32_t glow_margin(const glow_sprite *sprite, uint32_t scale);

/* The file's background colour as 0xRRGGBB: what GLOW_SOLID draws on. */
uint32_t glow_background(const glow_sprite *sprite);

/* Length of one pass of the animation in milliseconds; 0 for a single frame. */
double glow_duration_ms(const glow_sprite *sprite);
uint32_t glow_frame_count(const glow_sprite *sprite);
/* False means nothing changes over time: render once and keep the texture. */
bool glow_is_animated(const glow_sprite *sprite);

/* Render the sprite as it is at `time_ms` into `out` (RGBA8, width * height * 4 bytes).
   Returns 0 on success. */
int glow_render(glow_sprite *sprite, double time_ms, uint32_t scale, uint32_t mode,
                uint8_t *out, size_t out_len);

/* Render a blend of two frames, t in 0..1, for a game that drives the transition itself. */
int glow_render_blend(glow_sprite *sprite, uint32_t frame_a, uint32_t frame_b, float t,
                      double palette_ms, uint32_t scale, uint32_t mode,
                      uint8_t *out, size_t out_len);

/* ---- For a renderer on a GPU ------------------------------------------------------------
   It does not read the file: for a moment in time it asks for the splats to draw, draws each as
   a quad whose fragment shader evaluates the outline from the radii table, into a body layer
   and a light layer, and resolves the two. web/glow.js is that renderer for WebGL2 and the
   reference for the shaders. */

/* One splat to draw. Twenty-four floats: six vec4 attributes. */
typedef struct glow_instance {
    float cell_x, cell_y;   /* the cell, in cells from the top-left of the render, margin included */
    float shape_a, shape_b; /* rows of the radii table to morph between */
    float body[4];          /* added to the body layer where the splat is full: rgb * count, count
                               (count = coverage * the splat's weight) */
    float light[3];         /* added to the light layer, exposure included */
    float morph;            /* 0..1 from shape_a to shape_b */
    float size, stretch, rotation, core;
    float power, hole, dx, dy;
    float reach;            /* half-size of the quad in cells, before 1.5 pixels of edge */
    float cover;            /* added to coverage, in the light layer's fourth channel */
    float pad[2];
} glow_instance;

/* sizeof(glow_instance) / sizeof(float), for a renderer to check its layout against. */
uint32_t glow_instance_floats(void);
/* Radii per shape in the table below. */
uint32_t glow_radii_n(void);
uint32_t glow_shape_count(const glow_sprite *sprite);
/* The outlines: one row of glow_radii_n() radii per shape, from angle 0 (+x) clockwise, y down.
   Returns the rows written, at most `rows`. */
size_t glow_shape_radii(const glow_sprite *sprite, float *out, size_t rows);
/* Five floats: background in linear light (r, g, b), bloom, scanlines. */
void glow_finish(const glow_sprite *sprite, float *out);
/* The splats to draw at `time_ms`. One per cell is always room enough. Returns the count. */
size_t glow_instances(const glow_sprite *sprite, double time_ms, glow_instance *out, size_t capacity);
/* Size in cells, without the margin. */
uint32_t glow_cells_wide(const glow_sprite *sprite);
uint32_t glow_cells_high(const glow_sprite *sprite);

/* For a host that cannot allocate in the library's memory itself (a web page driving the
   WebAssembly build): a buffer to fill or to render into, and its return. */
uint8_t *glow_alloc(size_t len);
void glow_dealloc(uint8_t *ptr, size_t len);

#ifdef __cplusplus
}
#endif

#endif
