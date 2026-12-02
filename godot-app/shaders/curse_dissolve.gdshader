shader_type canvas_item;

// Sharp geometric grid-cell dissolve with #36C2CF Instrument Cyan purge edge.
// Guaranteed zero glowing specks at amount == 0.0 (per shader-programming skill)
// and 100% transparent at amount == 1.0. Uses alpha fade (no `discard`) for mobile GPUs.

uniform float amount : hint_range(0.0, 1.0) = 0.0;
uniform float edge_width : hint_range(0.02, 0.25) = 0.09;
uniform float grid_cells : hint_range(6.0, 48.0) = 18.0;
uniform vec4 edge_color : source_color = vec4(0.212, 0.761, 0.812, 1.0);

float hash21(vec2 p) {
	p = fract(p * vec2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}

void fragment() {
	vec4 base = COLOR;
	if (amount <= 0.0005) {
		COLOR = base;
	} else {
		vec2 cell = floor(UV * grid_cells);
		// Quantized cell hash mapped cleanly into (0.01, 0.99) + slight directional wipe
		float cell_noise = hash21(cell);
		float n = clamp(cell_noise * 0.78 + (1.0 - UV.y) * 0.22, 0.005, 0.995);

		// Edge band starts strictly below 0 at amount == 0 -> zero specks when idle
		float cut = amount * (1.0 + edge_width) - edge_width;
		float alive = step(cut, n);
		float edge_t = smoothstep(cut, cut + edge_width, n);

		vec3 rgb = mix(edge_color.rgb, base.rgb, edge_t);
		float out_alpha = base.a * alive * (1.0 - smoothstep(0.94, 1.0, amount));
		COLOR = vec4(rgb, out_alpha);
	}
}
