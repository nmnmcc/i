// SPDX-License-Identifier: GPL-3.0-or-later

// The spheres, their materials, and what a ray does when it meets them.

(
	(random_in_ball) = raytracer/chance,
	(#Vec, add, dot, reflect, scale, sub, unit) = raytracer/vectors,
)

(
	#Ray(..),
	#Matte(..),
	#Mirror(..),
	Material,
	#Sphere(..),
	#Hit(..),
	world,
	intersect,
	scatter,
)

#Ray = (origin = #Vec, direction = #Vec)

#Matte = (albedo = Float)
#Mirror = (albedo = Float, fuzz = Float)
Material = #Matte | #Mirror

#Sphere = (center = #Vec, radius = Float, material = Material)
#Hit = (distance = Float, point = #Vec, normal = #Vec, material = Material)

// The ground, a dark ball, a polished mirror, and a dull, rough one.
world = arrays.of(
	#Sphere(center = #Vec(0.0, -100.5, -1.0), radius = 100.0, material = #Matte(albedo = 0.6)),
	#Sphere(center = #Vec(0.0, 0.0, -1.2), radius = 0.5, material = #Matte(albedo = 0.15)),
	#Sphere(center = #Vec(-1.1, 0.0, -1.1), radius = 0.5, material = #Mirror(albedo = 0.85, fuzz = 0.0)),
	#Sphere(center = #Vec(1.1, 0.0, -1.1), radius = 0.5, material = #Mirror(albedo = 0.35, fuzz = 0.2)),
)

// Where a ray enters a sphere. The smallest distance keeps a surface from being hit by the rays that leave it.
intersect = (sphere : #Sphere, ray : #Ray) -> Option[#Hit] {
	offset = sub(ray.origin, sphere.center)
	a = dot(ray.direction, ray.direction)
	half_b = dot(offset, ray.direction)
	discriminant = half_b * half_b - a * { dot(offset, offset) - sphere.radius * sphere.radius }
	@if(discriminant < 0.0, #None(), {
		distance = { -half_b - math.sqrt(discriminant) } / a
		@if(distance < 0.001, #None(), {
			point = add(ray.origin, scale(ray.direction, distance))
			normal = scale(sub(point, sphere.center), 1.0 / sphere.radius)
			#Some(#Hit(distance = distance, point = point, normal = normal, material = sphere.material))
		})
	})
}

// The share of the light that a surface keeps and the ray that leaves it, unless the surface absorbs the light.
scatter = (#Matte(albedo = albedo), _ : #Ray, hit : #Hit) {
	direction = add(hit.normal, unit(random_in_ball()))
	#Some((albedo, #Ray(origin = hit.point, direction = direction)))
} & (#Mirror(albedo = albedo, fuzz = fuzz), ray : #Ray, hit : #Hit) {
	direction = add(reflect(unit(ray.direction), hit.normal), scale(random_in_ball(), fuzz))
	@if(dot(direction, hit.normal) > 0.0, #Some((albedo, #Ray(origin = hit.point, direction = direction))), #None())
}
