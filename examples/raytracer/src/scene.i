// SPDX-License-Identifier: GPL-3.0-or-later

// The spheres, their materials, and what a ray does when it meets them.

(
	raytracer/chance,
	(#Vec) = raytracer/vectors,
)

(
	#Ray(..),
	#Matte(..),
	#Mirror(..),
	Material,
	#Sphere(..),
	#Hit(..),
	#Bounce(..),
	world,
	intersect,
	scatter,
)

// #Ray is a ray of light, from an origin in a direction.
#Ray = (origin = #Vec, direction = #Vec)

#Matte = (albedo = Float)
#Mirror = (albedo = Float, fuzz = Float)

// Material is the material of a surface, which keeps the share 'albedo' of the light that meets it. A mirror reflects
// rays, blurred by 'fuzz', and a matte surface scatters them.
Material = #Matte | #Mirror

// #Sphere is a ball of one material.
#Sphere = (center = #Vec, radius = Float, material = Material)

// #Hit is where a ray meets a surface: how far along the ray, the point, the normal there, and the material.
#Hit = (distance = Float, point = #Vec, normal = #Vec, material = Material)

// #Bounce is the ray that leaves a surface, and the share of the light that the surface keeps.
#Bounce = (albedo = Float, ray = #Ray)

// world is what the picture shows: the ground, a dark ball, a polished mirror, and a dull, rough one.
world = arrays.of(
	#Sphere(center = #Vec(0.0, -100.5, -1.0), radius = 100.0, material = #Matte(albedo = 0.6)),
	#Sphere(center = #Vec(0.0, 0.0, -1.2), radius = 0.5, material = #Matte(albedo = 0.15)),
	#Sphere(center = #Vec(-1.1, 0.0, -1.1), radius = 0.5, material = #Mirror(albedo = 0.85, fuzz = 0.0)),
	#Sphere(center = #Vec(1.1, 0.0, -1.1), radius = 0.5, material = #Mirror(albedo = 0.35, fuzz = 0.2)),
)

// smallest_distance keeps a surface from being hit by the rays that leave it.
smallest_distance = 0.001

// intersect returns where 'ray' enters 'sphere', if it does.
intersect = (sphere : #Sphere, ray : #Ray) -> Option[#Hit] {
	offset = vectors.subtract(ray.origin, sphere.center)
	a = vectors.dot(ray.direction, ray.direction)
	half_b = vectors.dot(offset, ray.direction)
	discriminant = half_b * half_b - a * { vectors.dot(offset, offset) - sphere.radius * sphere.radius }
	@if(discriminant < 0.0, #None(), {
		distance = { -half_b - math.sqrt(discriminant) } / a
		@if(distance < smallest_distance, #None(), {
			point = vectors.add(ray.origin, vectors.scale(ray.direction, distance))
			normal = vectors.scale(vectors.subtract(point, sphere.center), 1.0 / sphere.radius)
			#Some(#Hit(distance = distance, point = point, normal = normal, material = sphere.material))
		})
	})
}

// scatter returns the bounce of 'ray' at 'hit' off a surface of 'material', unless the surface absorbs the light.
scatter : (Material, #Ray, #Hit) <- (#Random) -> Option[#Bounce] =
	  (#Matte(albedo), _, hit) {
		direction = vectors.add(hit.normal, vectors.unit(chance.random_in_ball()))
		#Some(#Bounce(albedo = albedo, ray = #Ray(origin = hit.point, direction = direction)))
	  }
	& (#Mirror(albedo, fuzz), ray, hit) {
		reflected = vectors.reflect(vectors.unit(ray.direction), hit.normal)
		direction = vectors.add(reflected, vectors.scale(chance.random_in_ball(), fuzz))
		@if(
			vectors.dot(direction, hit.normal) > 0.0,
			#Some(#Bounce(albedo = albedo, ray = #Ray(origin = hit.point, direction = direction))),
			#None(),
		)
	}
