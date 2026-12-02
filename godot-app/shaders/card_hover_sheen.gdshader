shader_type canvas_item;

// Subtle angled brushed-graphite specular sheen for hovered/dragged Git Spire cards.
// Strictly 0.0 at idle -> passes incoming COLOR untouched (zero static neon/bloom).

uniform float hover_amount : hint_range(0.0, 1.0) = 0.0;
uniform float sheen_pos : hint_range(-0.5, 1.5) = 0.35;
uniform vec4 sheen_color : source_color = vec4(0.933, 0.949, 0.965, 1.0);
uniform vec4 rim_color : source_color = vec4(1.0, 0.369, 0.102, 1.0);

void fragment() {
	vec4 base = COLOR;
	if (hover_amount <= 0.001) {
		COLOR = base;
	} else {
		// Angled 32-degree diagonal specular sweep across card surface
		float diag = UV.x * 0.82 + UV.y * 0.57;
		float dist = abs(diag - sheen_pos);
		float band = 1.0 - smoothstep(0.02, 0.20, dist);

		// Subtle micro brushed-graphite horizontal grain strictly inside the specular band
		float brush = 0.86 + 0.14 * sin(UV.y * 260.0);

		// Crisp 1-2% edge catch-light along top/left bezel
		float edge_x = min(UV.x, 1.0 - UV.x);
		float edge_y = min(UV.y, 1.0 - UV.y);
		float rim = (1.0 - smoothstep(0.0, 0.035, min(edge_x, edge_y))) * 0.14;

		vec3 add_light = sheen_color.rgb * (band * brush * 0.13 * hover_amount)
			+ rim_color.rgb * (rim * hover_amount);
		COLOR = vec4(base.rgb + add_light * base.a, base.a);
	}
}
