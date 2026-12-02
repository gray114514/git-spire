shader_type canvas_item;

// Crisp 120ms horizontal RGB/scanline tear burst for merge conflict triggers.
// Driven by `intensity` (0.0 at idle -> fully transparent overlay, zero visual bleed).

uniform sampler2D screen_tex : hint_screen_texture, filter_linear;
uniform float intensity : hint_range(0.0, 1.0) = 0.0;
uniform float time_phase : hint_range(0.0, 100.0) = 0.0;
uniform vec4 alert_color : source_color = vec4(1.0, 0.231, 0.306, 1.0);

float hash11(float p) {
	p = fract(p * 0.1031);
	p *= p + 33.33;
	p *= p + p;
	return fract(p);
}

void fragment() {
	if (intensity <= 0.001) {
		COLOR = vec4(0.0);
	} else {
		// Discrete horizontal scanline bands (18..36 bands)
		float band_id = floor(UV.y * 28.0);
		float rnd = hash11(band_id + floor(time_phase * 24.0) * 17.0);
		float tear_mask = step(0.62, rnd);
		float shift_dir = (hash11(band_id * 3.7 + 1.3) - 0.5) * 2.0;
		float tear_px = shift_dir * tear_mask * intensity * 14.0;
		float uv_shift_x = tear_px * SCREEN_PIXEL_SIZE.x;
		float chroma_x = intensity * 5.0 * SCREEN_PIXEL_SIZE.x;

		vec2 uv_base = vec2(clamp(SCREEN_UV.x + uv_shift_x, 0.0, 1.0), SCREEN_UV.y);
		float r = texture(screen_tex, vec2(clamp(uv_base.x + chroma_x, 0.0, 1.0), uv_base.y)).r;
		float g = texture(screen_tex, uv_base).g;
		float b = texture(screen_tex, vec2(clamp(uv_base.x - chroma_x, 0.0, 1.0), uv_base.y)).b;

		// Subtle crisp crimson scanline accent strictly on torn bands
		float scan = step(0.5, fract(UV.y * 120.0)) * 0.18 * tear_mask * intensity;
		vec3 rgb = mix(vec3(r, g, b), alert_color.rgb, scan);
		COLOR = vec4(rgb, clamp(intensity * 0.92, 0.0, 1.0));
	}
}
