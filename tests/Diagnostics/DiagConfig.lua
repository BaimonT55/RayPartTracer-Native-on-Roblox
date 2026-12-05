--!strict
-- Pure test matrix. Run from a Studio client with Mesh & Image APIs enabled.
return {
	materials = {
		"Plastic", "SmoothPlastic", "Neon", "Glass", "Metal", "Foil", "DiamondPlate",
		"Wood", "WoodPlanks", "Brick", "Concrete", "Marble", "Fabric", "Ice",
	},
	geometries = { "Box", "Sphere" },
	modes = { "RayTracing", "PathTracing" },
	details = { 0, 0.6 },
	samples = { 1, 4, 16, 64, 256, 1024 },
	sizes = { 128, 256, 512, 768, 1024 },
	seed = 123456,
	resolution = 256,
}
