//
//  SnowShaders.swift
//  SnowMagic
//
//  Created by Andreas Verhoeven on 11/12/2026.
//  Copyright © 2026 Andreas Verhoeven.
//

import Foundation

/// The shaders of the snow, compiled when the app runs, and what they share with the Swift code.
enum SnowShaders {
	static let maximumLedges = 32
	static let maximumTouches = 8
	static let maximumTaps = 8
	static let bucketSize = 12
	/// The most grains that can be handed over to the snow of the tab bar in a frame, and the numbers that one grain takes: place, speed, age, seed, fade and clump.
	static let handOverCapacity = 256
	static let handOverStride = 8
	/// The statistics of a frame: the grains per ledge, the total grains, the total flakes, a fast ledge, and from 64 the grains at the ends of each ledge.
	static let statsLength = 128
	static let grainStatsIndex = 32
	static let flakeStatsIndex = 33
	static let cellSize = Float(3)
	static let grainArea = Float(1.6)
	static let fieldScale = Float(2)
	static let grainBytes = 64
	static let flakeBytes = 48
	static let ledgeBytes = 48
	static let motionBytes = 16
	static let ledgeStateBytes = 8
	static let releaseBytes = 24

	enum Slot: Int, CaseIterable {
		case grains, freeList, freeCount, flakes, params, ledges, stats, releases, ledgeStates, motions, ledgeInputs, touches, taps
		/// The grains that this snow hands over, and the grains that another snow handed over.
		case handOver, handedOver
		case predicted, predictedOut, gridCounts, gridIndices
	}

	private static let slotDefinitions = Slot.allCases.map { slot -> String in
		let name = String(describing: slot)
		return "#define kSlot\(name.prefix(1).uppercased())\(name.dropFirst()) \(slot.rawValue)"
	}.joined(separator: "\n")

	static let source = """
#include <metal_stdlib>
using namespace metal;

\(slotDefinitions)
constant uint kGrainStat = \(grainStatsIndex);
constant uint kFlakeStat = \(flakeStatsIndex);

// MARK: Shared types. Swift has the same structs, or their sizes.

struct GrainParams {
	float2 viewSize;
	float2 gravityDirection;
	float stepTime;
	float frameTime;
	float time;
	/// 1 while the snow fades out: no new flakes, and flakes do not land.
	float isDissolving;
	float flakeCount;
	uint capacity;
	uint flakeCapacity;
	uint ledgeCount;
	uint gridWidth;
	uint gridHeight;
	/// The ledges whose place is free again: grains forget that they were inside them.
	uint clearIgnoreMask;
	/// The ledges whose snow is removed.
	uint killMask;
	uint substepIndex;
	uint substepCount;
	uint iterations;
	uint frameIndex;
	uint touchCount;
	uint tapCount;
	/// The top of the tab bar, and the place of the surface of the tab bar.
	float tabBarMinY;
	uint tabBarSlot;
	/// The time since the snow was shaken off the surfaces, as long as the shaken snow falls. Otherwise 0.
	float shakeAge;
	/// 1 in the first frame of a shake.
	float shakeKick;
	/// 1 for snow that hands the snow that lies on the tab bar over to the snow of the tab bar.
	float handsOver;
	/// For the snow of the tab bar, when snow is handed over to it: the place of the snow of the tab bar in the space of the snow that hands over, and the thickness of the snow on the tab bar, in points.
	float2 handOverOrigin;
	float handOverThickness;
	/// How fast the content scrolls on the screen, in points per second.
	float2 scrollVelocity;
};

struct LedgeInput {
	/// The left, top, width and height. A surface without a width is a place that is free.
	float4 frame;
	float cornerRadius;
	/// A random number that is new for every surface that takes this place.
	float seed;
	/// 1 for a surface that is scrolled away: its snow sleeps where it was.
	float isDormant;
};

struct Touch {
	float2 from;
	float2 to;
	float2 velocity;
};

struct Tap {
	float2 position;
	float strength;
};

struct LedgeMotion {
	float2 origin;
	float seed;
};

struct Ledge {
	float4 frame;
	float2 delta;
	float2 velocity;
	float cornerRadius;
	float seed;
	float isDormant;
};

struct Grain {
	float2 position;
	float2 velocity;
	float drag;
	float seed;
	float releaseAge;
	float releaseDuration;
	float releaseDirection;
	float age;
	uint ignoreMask;
	uint alive;
	/// The clump that a loose grain belongs to. It is 0 for a grain that lies on a surface.
	float patch;
	/// Positive while the grain holds on to a surface, and counting down to 0. Negative while the grain fades in, counting up to 0.
	float fade;
	/// The surface that the grain rests on, as its place plus 1: the grain moves with that surface, and touches no other surface. 0 for a grain that rests on no surface.
	uint anchor;
};

struct Flake {
	float2 position;
	float2 velocity;
	float age;
	float swayAmplitude;
	float swayFrequency;
	float swayPhase;
	float radius;
	float alpha;
	float depth;
	uint alive;
};

struct Release {
	uint ledge;
	float centerX;
	float halfWidth;
	float direction;
	float duration;
	float part;
};

struct LedgeState {
	float seed;
	float rest;
};

struct RenderUniforms {
	float2 viewSize;
	float opacity;
	float4 snowColor;
	float4 shadeColor;
	float4 shadowColor;
	float2 gravityDirection;
};

#define checkSize(type, bytes) static_assert(sizeof(type) == bytes, #type " does not have the size that the Swift side expects")
checkSize(GrainParams, \(MemoryLayout<SnowParams>.stride));
checkSize(LedgeInput, \(MemoryLayout<SnowLedgeInput>.stride));
checkSize(Touch, \(MemoryLayout<SnowTouch>.stride));
checkSize(Tap, \(MemoryLayout<SnowTap>.stride));
checkSize(RenderUniforms, \(MemoryLayout<SnowRenderUniforms>.stride));
checkSize(Grain, \(grainBytes));
checkSize(Flake, \(flakeBytes));
checkSize(Ledge, \(ledgeBytes));
checkSize(LedgeMotion, \(motionBytes));
checkSize(LedgeState, \(ledgeStateBytes));
checkSize(Release, \(releaseBytes));

constant uint kBucketSize = \(bucketSize);
constant float kFadeInDuration = 0.9;
constant uint kHandOverCapacity = \(handOverCapacity);
/// The number of numbers that a handed over grain takes in the buffer: the place, the speed, the age, the seed, the fade in and the clump.
constant uint kHandOverStride = \(handOverStride);
constant float kCornerRim = 40.0;
constant float kCornerMinimumWidth = 160.0;
/// The first place in the statistics for the number of grains on the corners: two for each ledge, for the left end and the right end.
constant uint kCornerStats = 64;
/// The chance that a flake that lands on a corner of a full ledge still adds snow to the corner.
constant float kCornerLandingChance = 0.25;
/// The load of a corner, in points of snow over its rim, from which part of it breaks off.
constant float kCornerLoad = 2.6;
// A grain stays on its surface until it is further away from it than this.
constant float kAnchorReach = 24.0;

// MARK: Tuning

constant float kRadius = 0.7;
constant float kCellSize = \(cellSize);
constant float kGrainArea = \(grainArea);
constant float kGravity = 900.0;
constant float kFriction = 0.4;
constant float kLedgeFriction = 0.9;
constant float kAdhesion = 400.0;
constant float kAdhesionRange = 0.8;
constant float kCohesion = 0.25;
constant float kPushStiffness = 0.5;
constant float kReleasePush = 160.0;
constant float kDamping = 0.3;
/// How well touching grains hold on to each other, whatever the pressure, in points per second squared.
constant float kShear = 300.0;
constant float kTurbulence = 900.0;
/// How far loose grains push each other apart when they land, so they spread over the surface.
constant float kSpread = 0.045;
/// The snow never gets thicker than this, in points, when it comes from flakes. A pile comes loose long before that.
constant float kMaximumThickness = 1.2;
constant float kTouchRadius = 36.0;
constant float kTapRadius = 64.0;
/// Flakes land less on a rounded end where the slope is steeper: the sine of the slope where the landing starts to get less, and where it stops.
constant float kLandingSlopeStart = 0.45;
constant float kLandingSlopeEnd = 0.8;
constant uint kMaximumLedges = \(maximumLedges);
constant float kShedStartSpeed = 4000.0;
constant float kShedSpeedRange = 2500.0;
constant float kMaximumShed = 0.25;

// MARK: Snowfall

constant float kReferenceArea = 393.0 * 852.0;
constant float kFlakesPerSecond = 3.2;
constant float kMaximumAmbientFlakes = 88.0;
constant float kFallSpeedScale = 0.76;
constant float kAverageFallSpeed = 55.0 * kFallSpeedScale;
constant float kAverageFlightFraction = 0.7;
constant float kLandingThreshold = 0.6;
constant float kCollapseThreshold = 0.9;
constant float kGrainsPerFlake = 8.0;

float snowAreaScale(constant GrainParams &params) {
	return params.viewSize.x * params.viewSize.y / kReferenceArea;
}

float snowTargetFlakes(constant GrainParams &params) {
	return (params.isDissolving > 0.5 ? 0.0 : min(kMaximumAmbientFlakes * snowAreaScale(params), float(params.flakeCapacity)));
}

// The missing flakes appear one by one, not all in the same frame.
float snowRespawnChance(constant GrainParams &params) {
	float missingFlakes = max(1.0, snowTargetFlakes(params) - params.flakeCount);
	return min(kFlakesPerSecond * snowAreaScale(params) * params.frameTime / missingFlakes, 1.0);
}

bool snowCanLand(constant GrainParams &params) {
	return params.gravityDirection.y > kLandingThreshold && params.isDissolving < 0.5;
}

bool snowCollapseAllowed(constant GrainParams &params) {
	return params.gravityDirection.y > kCollapseThreshold && params.isDissolving < 0.5;
}

// How well snow stays on the surfaces: 1 while the content scrolls slowly, less when it scrolls so fast that snow comes loose.
float shedGrip(constant GrainParams &params) {
	float looseness = clamp((length(params.scrollVelocity) - kShedStartSpeed) / kShedSpeedRange, 0.0, 1.0);
	return 1.0 - kMaximumShed * looseness * looseness * (3.0 - 2.0 * looseness);
}

// When the snow starts from nothing, flakes appear all over the view at once, as many as a snowfall that has been going on for a while.
float snowPrefillFlakes(constant GrainParams &params) {
	float target = snowTargetFlakes(params);
	if (params.flakeCount > 0.5 || target <= 0.0) {
		return 0.0;
	}

	float flakesInAir = kFlakesPerSecond * snowAreaScale(params) * kAverageFlightFraction * params.viewSize.y / kAverageFallSpeed;
	return min(flakesInAir, target);
}

// MARK: Helpers

float hash11(uint x) {
	x ^= x >> 16;
	x *= 0x7feb352dU;
	x ^= x >> 15;
	x *= 0x846ca68bU;
	x ^= x >> 16;
	return float(x) / 4294967295.0;
}

/// The distance from a point to a rounded rectangle, positive outside it, with the direction away from the surface.
float signedDistance(float2 point, float4 rect, float cornerRadius, thread float2 &normal) {
	float2 halfSize = rect.zw * 0.5;
	float2 q = point - (rect.xy + halfSize);
	float rounding = min(cornerRadius, min(halfSize.x, halfSize.y));
	float2 d = abs(q) - (halfSize - rounding);
	float outside = length(max(d, 0.0));
	float distance = outside + min(max(d.x, d.y), 0.0) - rounding;
	float2 direction = float2(q.x < 0.0 ? -1.0 : 1.0, q.y < 0.0 ? -1.0 : 1.0);
	if (outside > 0.0001) {
		normal = direction * max(d, 0.0) / outside;
	} else {
		normal = d.x > d.y ? float2(direction.x, 0.0) : float2(0.0, direction.y);
	}
	return distance;
}

float4 ledgeRect(Ledge ledge, float fraction) {
	return float4(ledge.frame.xy + ledge.delta * fraction, ledge.frame.zw);
}

// Whether a ledge is at the top of the tab bar, or lower (up to 24 points above it): the tab bar is in front of it, so no snow lands on it.
bool isPastTabBar(uint k, Ledge ledge, constant GrainParams &params) {
	return k != params.tabBarSlot && ledge.frame.y + ledge.delta.y > params.tabBarMinY - 24.0;
}

// Whether a grain touches a surface: it touches the surface that it rests on, or all surfaces when it rests on none, and no surface that it ignores.
bool touches(Grain grain, uint k) {
	return (grain.ignoreMask & (1u << k)) == 0u && (grain.anchor == 0u || grain.anchor == k + 1u);
}

/// How much a grain lies on a ledge: 1 for snow on the top or against the side of the surface, and 0 for snow that is further away than the pile is thick.
float carryAmount(float2 position, Ledge ledge, float fraction, constant GrainParams &params) {
	if (ledge.frame.z <= 0.0) {
		return 0.0;
	}
	float2 normal;
	float distance = signedDistance(position, ledgeRect(ledge, fraction), ledge.cornerRadius, normal);
	float facing = dot(normal, params.gravityDirection);
	return (1.0 - smoothstep(12.0, 16.0, distance)) * (1.0 - smoothstep(-0.2, 0.4, facing));
}

/// How much a grain still holds on to its surroundings: it lets go when it is released, or when a finger or a tap kicked it, and it holds again after that.
float holdAmount(Grain grain) {
	float hold = 1.0;
	if (grain.releaseAge >= 0.0) {
		float t = clamp(grain.releaseAge / (0.5 * grain.releaseDuration), 0.0, 1.0);
		hold = 1.0 - 0.92 * smoothstep(0.0, 1.0, t);
	}
	if (grain.fade > 0.0) {
		hold = min(hold, 1.0 - 0.9 * smoothstep(0.0, 0.2, grain.fade));
	}
	return hold;
}

float ledgeTop(Ledge ledge, float x) {
	float2 origin = ledge.frame.xy + ledge.delta;
	float rounding = min(ledge.cornerRadius, min(ledge.frame.z, ledge.frame.w) * 0.5);
	float offset = clamp(x - origin.x, 0.0, ledge.frame.z);
	float edge = min(offset, ledge.frame.z - offset);
	if (edge >= rounding) {
		return origin.y;
	}
	float across = rounding - edge;
	return origin.y + rounding - sqrt(max(rounding * rounding - across * across, 0.0));
}

float2 flakeVelocity(float depth, constant GrainParams &params) {
	return params.gravityDirection * (35.0 + 40.0 * depth) * kFallSpeedScale;
}


// The ledges that a position is in or against.
uint touchedLedgesMask(float2 position, device const Ledge *ledges, constant GrainParams &params) {
	uint mask = 0u;
	for (uint k = 0; k < params.ledgeCount; k++) {
		if (ledges[k].frame.z <= 0.0) {
			continue;
		}
		float2 normal;
		if (signedDistance(position, ledges[k].frame, ledges[k].cornerRadius, normal) < kRadius) {
			mask |= (1u << k);
		}
	}
	return mask;
}

uint spawnGrain(float2 position, float2 velocity, float age, uint seedBase, device Grain *grains, device uint *freeList, device atomic_uint *freeCount, device const Ledge *ledges, constant GrainParams &params) {
	uint previousCount = atomic_fetch_sub_explicit(freeCount, 1, memory_order_relaxed);
	if (previousCount == 0 || previousCount > params.capacity) {
		atomic_fetch_add_explicit(freeCount, 1, memory_order_relaxed);
		return 0xFFFFFFFFu;
	}

	uint slot = freeList[previousCount - 1];
	Grain grain;
	grain.position = position;
	grain.velocity = velocity;
	grain.drag = 2.4 + 2.0 * hash11(seedBase + 1u);
	grain.seed = hash11(seedBase + 2u);
	grain.releaseAge = -1.0;
	grain.releaseDuration = 0.0;
	grain.releaseDirection = 0.0;
	grain.age = age;
	grain.alive = 1;
	grain.patch = 0.0;
	// A negative value counts up to zero while the grain fades in.
	grain.fade = -kFadeInDuration;
	grain.ignoreMask = touchedLedgesMask(grain.position, ledges, params);
	grain.anchor = 0u;
	grains[slot] = grain;
	return slot;
}

// MARK: Grain kernels

kernel void grainReset(uint id [[thread_position_in_grid]], device Grain *grains [[buffer(kSlotGrains)]], device uint *freeList [[buffer(kSlotFreeList)]], device atomic_uint *freeCount [[buffer(kSlotFreeCount)]], device Flake *flakes [[buffer(kSlotFlakes)]], constant GrainParams &params [[buffer(kSlotParams)]]) {
	if (id < params.capacity) {
		grains[id].alive = 0;
		freeList[id] = params.capacity - 1 - id;
		if (id == 0) {
			atomic_store_explicit(freeCount, params.capacity, memory_order_relaxed);
		}
	}
	if (id < params.flakeCapacity) {
		flakes[id].alive = 0;
	}
}

/// Works out how every surface moved since the last frame, and how well snow stays on it.
kernel void prepareLedges(uint k [[thread_position_in_grid]], constant LedgeInput *inputs [[buffer(kSlotLedgeInputs)]], device LedgeMotion *motions [[buffer(kSlotMotions)]], device Ledge *ledges [[buffer(kSlotLedges)]], device atomic_uint *stats [[buffer(kSlotStats)]], constant GrainParams &params [[buffer(kSlotParams)]]) {
	if (k >= kMaximumLedges) {
		return;
	}

	LedgeInput input = inputs[k];
	LedgeMotion motion = motions[k];
	Ledge ledge;
	ledge.frame = float4(0.0);
	ledge.delta = float2(0.0);
	ledge.velocity = float2(0.0);
	ledge.cornerRadius = 0.0;
	ledge.seed = 0.0;
	ledge.isDormant = 0.0;
	if (k >= params.ledgeCount || input.frame.z <= 0.0) {
		motion.seed = 0.0;
		motions[k] = motion;
		ledges[k] = ledge;
		return;
	}

	if (motion.seed != input.seed) {
		motion.origin = input.frame.xy;
		motion.seed = input.seed;
	}
	// The ledge is where it was, and the delta says where it goes in this frame. A surface that is scrolled away has no size: nothing lands on it, collides with it or sticks to it, and its snow sleeps.
	ledge.frame = float4(motion.origin, (input.isDormant > 0.5 ? float2(0.0) : input.frame.zw));
	ledge.delta = input.frame.xy - motion.origin;
	ledge.velocity = ledge.delta / params.frameTime;
	ledge.cornerRadius = input.cornerRadius;
	ledge.seed = input.seed;
	ledge.isDormant = input.isDormant;
	motion.origin = input.frame.xy;
	motions[k] = motion;
	ledges[k] = ledge;
}

/// Puts the snow that another snow handed over on the tab bar.
kernel void ingestGrains(uint id [[thread_position_in_grid]], const device uint *outbox [[buffer(kSlotHandedOver)]], device Grain *grains [[buffer(kSlotGrains)]], device uint *freeList [[buffer(kSlotFreeList)]], device atomic_uint *freeCount [[buffer(kSlotFreeCount)]], device const Ledge *ledges [[buffer(kSlotLedges)]], constant GrainParams &params [[buffer(kSlotParams)]]) {
	if (id >= min(outbox[0], kHandOverCapacity) || params.ledgeCount == 0) {
		return;
	}

	uint base = 1 + id * kHandOverStride;
	float2 origin = params.handOverOrigin;
	float2 position = float2(as_type<float>(outbox[base]), as_type<float>(outbox[base + 1])) - origin;
	float2 velocity = float2(as_type<float>(outbox[base + 2]), as_type<float>(outbox[base + 3]));
	float age = as_type<float>(outbox[base + 4]);
	uint seed = id * 2654435761u + params.frameIndex * 40503u + outbox[base + 5];
	float fadeIn = as_type<float>(outbox[base + 6]);
	float patch = as_type<float>(outbox[base + 7]);
	Ledge ledge = ledges[0];

	bool isFlake = (fadeIn < 0.0);
	if (isFlake == true) {
		// The grain starts just above the snow that lies there, like grains that land from flakes always do.
		float thickness = params.handOverThickness;
		float edgeDistance = min(position.x - ledge.frame.x, ledge.frame.x + ledge.frame.z - position.x);
		bool isCornerLanding = (ledge.frame.z >= kCornerMinimumWidth && edgeDistance < kCornerRim && hash11(seed + 40u) < kCornerLandingChance);
		if (thickness >= kMaximumThickness && isCornerLanding == false) {
			return;
		}
		position.y = ledgeTop(ledge, position.x) - thickness - 1.0 - 4.0 * hash11(seed + 2u);
		age = 2.8 * smoothstep(0.7, 1.8, thickness);
	}
	if (isFlake == false) {
		// A grain that came from a ledge that went behind the tab bar can be inside it: it starts on the top edge.
		position.y = min(position.y, ledgeTop(ledge, position.x) - kRadius - 1.0 - 3.0 * hash11(seed + 3u));
	}
	uint slot = spawnGrain(position, velocity, age, seed, grains, freeList, freeCount, ledges, params);
	if (slot != 0xFFFFFFFFu && isFlake == false) {
		// The grain was lying there already: it does not fade in again.
		grains[slot].fade = 0.0;
		grains[slot].patch = patch;
	}
}

/// Counts the grains on every ledge, hands snow over to the tab bar, plows, releases clumps, and sheds snow from ledges that move fast.
kernel void grainFrame(uint id [[thread_position_in_grid]], device Grain *grains [[buffer(kSlotGrains)]], device atomic_uint *stats [[buffer(kSlotStats)]], const device Release *releases [[buffer(kSlotReleases)]], device const Ledge *ledges [[buffer(kSlotLedges)]], constant GrainParams &params [[buffer(kSlotParams)]], constant Touch *touches [[buffer(kSlotTouches)]], constant Tap *taps [[buffer(kSlotTaps)]], device atomic_uint *outbox [[buffer(kSlotHandOver)]]) {
	if (id >= params.capacity) {
		return;
	}
	Grain grain = grains[id];
	if (grain.alive == 0) {
		return;
	}

	// The snow of a surface that lost its place while it was scrolled away is gone.
	if (grain.anchor != 0u && (params.killMask & (1u << (grain.anchor - 1u))) != 0u) {
		grain.alive = 1;
		grain.age = -1.0;
		grains[id] = grain;
		return;
	}
	// The snow of a surface that is scrolled away sleeps where it was: it takes no part in anything, and wakes with its surface.
	if (grain.anchor != 0u && grain.anchor <= params.ledgeCount) {
		grain.alive = (ledges[grain.anchor - 1u].isDormant > 0.5 ? 2u : 1u);
		if (grain.alive == 2u) {
			grains[id] = grain;
			return;
		}
	}

	grain.ignoreMask &= ~params.clearIgnoreMask;
	if (grain.anchor != 0u && (params.clearIgnoreMask & (1u << (grain.anchor - 1u))) != 0u) {
		// The surface is gone: the snow falls, and it is not pushed out of the surfaces that it is in.
		grain.anchor = 0u;
		grain.ignoreMask |= touchedLedgesMask(grain.position, ledges, params);
	}
	// A shake throws the snow off the surfaces. A grain that is shaken off has a negative drag until the shake is over: it falls through the ledges, off the screen.
	if (params.shakeKick > 0.5) {
		uint shakeSeed = id * 2654435761u + params.frameIndex * 40503u;
		grain.drag = -abs(grain.drag);
		grain.releaseAge = -1.0;
		grain.velocity += float2((hash11(shakeSeed) - 0.5) * 360.0, -(40.0 + 260.0 * hash11(shakeSeed + 1u)));
		grain.patch = 0.1 + 0.9 * hash11(uint(max(floor(grain.position.x / 14.0), 0.0)) * 733u + 3u);
	} else if (grain.drag < 0.0 && params.shakeAge <= 0.0) {
		grain.drag = -grain.drag;
	}
	bool isShaken = (grain.drag < 0.0);
	// The snow that rests on the tab bar belongs to the snow of the tab bar: it is handed over to it, and goes away here.
	if (params.handsOver > 0.5 && isShaken == false && grain.anchor != 0u && grain.anchor - 1u == params.tabBarSlot) {
		uint entry = atomic_fetch_add_explicit(&outbox[0], 1, memory_order_relaxed);
		if (entry < kHandOverCapacity) {
			uint base = 1 + entry * kHandOverStride;
			atomic_store_explicit(&outbox[base], as_type<uint>(grain.position.x), memory_order_relaxed);
			atomic_store_explicit(&outbox[base + 1], as_type<uint>(grain.position.y), memory_order_relaxed);
			atomic_store_explicit(&outbox[base + 2], as_type<uint>(grain.velocity.x), memory_order_relaxed);
			atomic_store_explicit(&outbox[base + 3], as_type<uint>(grain.velocity.y), memory_order_relaxed);
			atomic_store_explicit(&outbox[base + 4], as_type<uint>(grain.age), memory_order_relaxed);
			atomic_store_explicit(&outbox[base + 5], as_type<uint>(grain.seed), memory_order_relaxed);
			atomic_store_explicit(&outbox[base + 6], as_type<uint>(grain.fade), memory_order_relaxed);
			atomic_store_explicit(&outbox[base + 7], as_type<uint>(grain.patch), memory_order_relaxed);
			// A negative age takes the grain away in `grainFinalize`.
			grain.age = -1.0;
			grains[id] = grain;
			return;
		}
	}
	grain.fade = (grain.fade > 0.0 ? max(grain.fade - params.frameTime, 0.0) : min(grain.fade + params.frameTime, 0.0));

	// A finger that swipes sideways over the snow is a plow: the snow in its way is carried along in front of the finger, and it piles up there.
	for (uint t = 0; t < params.touchCount; t++) {
		Touch touch = touches[t];
		float direction = (touch.velocity.x < 0.0 ? -1.0 : 1.0);
		float segmentLength = abs(touch.to.x - touch.from.x);
		float along = (grain.position.x - touch.from.x) * direction;
		bool isNextToFinger = abs(grain.position.y - touch.to.y) < kTouchRadius;
		if (isNextToFinger == true && along > -10.0 && along < segmentLength + 24.0) {
			uint plowSeed = id * 2654435761u + params.frameIndex * 40503u + t * 313u;
			float ahead = 3.0 + 22.0 * hash11(plowSeed);
			grain.position.x = touch.to.x + direction * ahead;
			grain.velocity = float2(clamp(touch.velocity.x * 0.9, -600.0, 600.0), grain.velocity.y * 0.5);
			grain.fade = 0.6;
			grain.patch = 0.1 + 0.9 * hash11(uint(max(floor(grain.position.y / 40.0), 0.0)) * 1031u + 7u);
		}
	}
	for (uint t = 0; t < params.tapCount; t++) {
		Tap tap = taps[t];
		float distance = length(grain.position - tap.position);
		if (distance < kTapRadius) {
			float falloff = 1.0 - smoothstep(0.0, kTapRadius, distance);
			uint tapSeed = id * 2654435761u + params.frameIndex * 40503u + t * 977u;
			float2 thrown = float2((hash11(tapSeed) - 0.5) * 130.0, -(120.0 + 180.0 * hash11(tapSeed + 1u))) * tap.strength;
			grain.velocity += thrown * (0.35 + 0.65 * falloff);
			grain.fade = 0.5;
			grain.patch = 0.1 + 0.9 * hash11(uint(max(floor(grain.position.x / 14.0), 0.0)) * 733u + 3u);
		}
	}
	if (grain.releaseAge >= 0.0) {
		grain.releaseAge += params.frameTime;
		if (grain.releaseAge > grain.releaseDuration) {
			grain.releaseAge = -1.0;
		}
	}

	for (uint k = 0; k < params.ledgeCount; k++) {
		Ledge ledge = ledges[k];
		if (ledge.frame.z <= 0.0 || isShaken == true) {
			continue;
		}

		float2 local = grain.position - ledge.frame.xy;
		float cornerDepth = min(ledge.cornerRadius, ledge.frame.z * 0.5) + 3.0;
		if (local.x < -2.0 || local.x > ledge.frame.z + 2.0 || local.y < -26.0 || local.y > cornerDepth) {
			continue;
		}

		// The snow on a rounded end adds to the load of that corner, and breaks off with it.
		float rim = min(kCornerRim, ledge.frame.z * 0.5);
		if (local.x < rim) {
			atomic_fetch_add_explicit(&stats[kCornerStats + 2u * k], 1, memory_order_relaxed);
		}
		if (ledge.frame.z - local.x < rim) {
			atomic_fetch_add_explicit(&stats[kCornerStats + 2u * k + 1u], 1, memory_order_relaxed);
		}
		Release release = releases[k];
		if (release.duration > 0.0) {
			// Only a part of the snow near the end comes loose, and its edge is ragged and lets go a little later than its middle, so it breaks up instead of sliding off as one block.
			float edge = abs(grain.position.x - release.centerX) / release.halfWidth;
			if (edge <= mix(0.55, 1.0, grain.seed) && fract(grain.seed * 7.31) < release.part) {
				grain.releaseAge = 0.0;
				grain.releaseDuration = release.duration * (1.0 + 0.7 * smoothstep(0.3, 1.0, edge));
				// Only the snow near the end that it breaks off over is pushed, where the rounded corner slopes down. Nothing makes snow on the flat part of a ledge slide sideways: it only loses its hold.
				float distanceToEnd = (release.direction > 0.0 ? ledge.frame.z - local.x : local.x);
				grain.releaseDirection = release.direction * (1.0 - smoothstep(14.0, 40.0, distanceToEnd));
			}
		}

		if (local.y > 3.0) {
			continue;
		}

		atomic_fetch_add_explicit(&stats[k], 1, memory_order_relaxed);

		// A ledge that moves fast shakes whole patches of snow loose. A patch is a stretch of the pile that goes together.
		float grip = shedGrip(params);
		if (grip < 1.0 && (grain.ignoreMask & (1u << k)) == 0u) {
			uint patchSeed = uint(max(floor(grain.position.x / 12.0) + 8.0, 0.0)) * 97u + k * 7919u + 13u;
			float patchValue = hash11(patchSeed);
			float threshold = 0.6 * patchValue + 0.4 * grain.seed;
			if (threshold > grip) {
				grain.ignoreMask |= (1u << k);
				float2 drift = float2(hash11(patchSeed + 1u) - 0.5, hash11(patchSeed + 2u) * -0.6) * 80.0;
				grain.velocity = clamp(params.scrollVelocity * 0.04, -60.0, 60.0) + drift + float2(0.0, 20.0 * grain.seed);
				grain.patch = 0.1 + 0.9 * hash11(patchSeed + 3u);
				grain.releaseAge = -1.0;
				grain.anchor = 0u;
			}
		}
	}
	atomic_fetch_add_explicit(&stats[kGrainStat], 1, memory_order_relaxed);
	grains[id] = grain;
}

kernel void flakeStep(uint id [[thread_position_in_grid]], device Flake *flakes [[buffer(kSlotFlakes)]], device Grain *grains [[buffer(kSlotGrains)]], device uint *freeList [[buffer(kSlotFreeList)]], device atomic_uint *freeCount [[buffer(kSlotFreeCount)]], device atomic_uint *stats [[buffer(kSlotStats)]], device const Ledge *ledges [[buffer(kSlotLedges)]], constant GrainParams &params [[buffer(kSlotParams)]]) {
	if (id >= params.flakeCapacity) {
		return;
	}
	Flake flake = flakes[id];
	float dt = params.frameTime;
	uint seed = id * 2654435761u + params.frameIndex * 40503u;

	if (flake.alive == 0) {
		float prefill = snowPrefillFlakes(params);
		bool isPrefill = (prefill > 0.5);
		if (float(id) >= (isPrefill == true ? prefill : snowTargetFlakes(params)) || (isPrefill == false && hash11(seed) >= snowRespawnChance(params))) {
			return;
		}

		// A new flake starts outside of the view, and reaches a random point of it.
		float depth = hash11(seed + 1u);
		float2 flowVelocity = flakeVelocity(0.5, params);
		float2 direction = flowVelocity / max(length(flowVelocity), 0.0001);
		float2 target = float2(hash11(seed + 2u) * params.viewSize.x, hash11(seed + 3u) * params.viewSize.y);
		float distance = 100000.0;
		if (direction.x > 0.001) {
			distance = min(distance, target.x / direction.x);
		} else if (direction.x < -0.001) {
			distance = min(distance, (params.viewSize.x - target.x) / -direction.x);
		}
		if (direction.y > 0.001) {
			distance = min(distance, target.y / direction.y);
		} else if (direction.y < -0.001) {
			distance = min(distance, (params.viewSize.y - target.y) / -direction.y);
		}
		distance += 20.0;
		// A flake of a snowfall that starts is already somewhere in the view, and fades in there, so it does not pop up.
		flake.position = (isPrefill == true ? target : target - direction * distance);
		flake.velocity = flakeVelocity(depth, params);
		flake.age = (isPrefill == true ? -0.5 : 0.0);
		flake.swayFrequency = 0.8 + depth * 0.6;
		flake.swayAmplitude = 14.0 * (0.5 + depth * 0.5) / flake.swayFrequency;
		flake.swayPhase = hash11(seed + 4u) * 6.2831853;
		flake.radius = 1.2 + 1.6 * depth;
		flake.alpha = 0.5 + 0.4 * depth;
		flake.depth = depth;
		flake.alive = 1;
		flakes[id] = flake;
		atomic_fetch_add_explicit(&stats[kFlakeStat], 1, memory_order_relaxed);
		return;
	}

	// The flake moves on towards the speed of the snowfall, so a tilt of the phone bends the way that flakes fall.
	float2 targetVelocity = flakeVelocity(flake.depth, params);
	flake.velocity += (targetVelocity - flake.velocity) * (1.0 - exp(-1.5 * dt));
	float2 previous = flake.position;
	flake.position += flake.velocity * dt;
	flake.age += dt;

	bool hasLanded = false;
	if (snowCanLand(params) == true && flake.velocity.y > 1.0) {
		for (uint k = 0; k < params.ledgeCount && hasLanded == false; k++) {
			Ledge ledge = ledges[k];
			float x = flake.position.x;
			float2 origin = ledge.frame.xy + ledge.delta;
			if (ledge.frame.z <= 0.0 || x < origin.x || x > origin.x + ledge.frame.z || isPastTabBar(k, ledge, params) == true) {
				continue;
			}

			// On a rounded end, flakes land where the surface is not too steep. Snow stays on a slope up to about 50 degrees, and not on a steeper part.
			float rounding = min(ledge.cornerRadius, ledge.frame.z * 0.5);
			float edgeDistance = min(x - origin.x, origin.x + ledge.frame.z - x);
			float slopeSine = (edgeDistance < rounding ? (rounding - edgeDistance) / max(rounding, 1.0) : 0.0);
			if (hash11(seed + 30u + k) >= 1.0 - smoothstep(kLandingSlopeStart, kLandingSlopeEnd, slopeSine)) {
				continue;
			}

			float grainCount = float(atomic_load_explicit(&stats[k], memory_order_relaxed));
			float thickness = grainCount * kGrainArea / ledge.frame.z;
			float surface = ledgeTop(ledge, x) - thickness;
			if (previous.y >= surface || flake.position.y < surface) {
				continue;
			}

			// The flake reaches the snow on this ledge. Every ledge that it still has to pass has the same chance of catching it.
			float candidates = 0.0;
			for (uint j = 0; j < params.ledgeCount; j++) {
				Ledge other = ledges[j];
				float2 otherOrigin = other.frame.xy + other.delta;
				if (other.frame.z > 0.0 && x >= otherOrigin.x && x <= otherOrigin.x + other.frame.z && ledgeTop(other, x) >= previous.y && isPastTabBar(j, other, params) == false) {
					candidates += 1.0;
				}
			}
			if (hash11(seed + 10u + k) * candidates >= 1.0) {
				continue;
			}

			hasLanded = true;
			// Now and then a corner gets some extra snow, also when the ledge is full, so a corner gets heavier than the rest of the ledge.
			bool isCornerLanding = (ledge.frame.z >= kCornerMinimumWidth && edgeDistance < kCornerRim && hash11(seed + 40u + k) < kCornerLandingChance);
			if (thickness < kMaximumThickness || isCornerLanding == true) {
				uint count = uint(kGrainsPerFlake + hash11(seed + 20u));
				// Few flakes make a thin layer, so each one spreads wider while the snow is thin. That keeps the layer closed.
				float spreadWidth = mix(80.0, 48.0, smoothstep(0.0, 1.2, thickness));
				if (thickness >= kMaximumThickness) {
					spreadWidth = 16.0;
				}
				for (uint i = 0; i < count; i++) {
					uint grainSeed = seed * 31u + i * 7u + k;
					float grainX = clamp(x + (hash11(grainSeed + 1u) - 0.5) * spreadWidth, origin.x + 0.06 * rounding + 2.0, origin.x + ledge.frame.z - 0.06 * rounding - 2.0);
					// The grain starts just above the surface where it is, also over a rounded end, so it does not hit a slope at speed.
					float2 position = float2(grainX, ledgeTop(ledge, grainX) - thickness - 1.0 - 4.0 * hash11(grainSeed + 2u));
					float2 velocity = params.gravityDirection * (8.0 + 12.0 * hash11(grainSeed + 3u)) + float2((hash11(grainSeed + 4u) - 0.5) * 12.0, 0.0);
					// Grains that land on bare snow-free ground are loose for a moment and spread out. Grains that land on snow that is already there stay where they land.
					float age = 2.8 * smoothstep(0.7, 1.8, thickness);
					spawnGrain(position, velocity, age, grainSeed, grains, freeList, freeCount, ledges, params);
				}
			}
		}
	}

	bool isGone = (flake.position.x < -40.0 || flake.position.x > params.viewSize.x + 40.0 || flake.position.y < -40.0 || flake.position.y > params.viewSize.y + 40.0);
	if (hasLanded == true || isGone == true) {
		flake.alive = 0;
	} else {
		atomic_fetch_add_explicit(&stats[kFlakeStat], 1, memory_order_relaxed);
	}
	flakes[id] = flake;
}

/// Orders a clump of the snow at a loaded corner to slide off.
kernel void collapseStep(uint k [[thread_position_in_grid]], device LedgeState *states [[buffer(kSlotLedgeStates)]], device Release *releases [[buffer(kSlotReleases)]], const device uint *stats [[buffer(kSlotStats)]], device const Ledge *ledges [[buffer(kSlotLedges)]], constant GrainParams &params [[buffer(kSlotParams)]]) {
	if (k >= params.ledgeCount) {
		return;
	}
	Ledge ledge = ledges[k];
	LedgeState state = states[k];
	Release release;
	release.ledge = k;
	release.centerX = 0.0;
	release.halfWidth = 0.0;
	release.direction = 0.0;
	release.duration = 0.0;
	release.part = 0.0;
	if (ledge.frame.z <= 0.0) {
		releases[k] = release;
		return;
	}

	uint seed = uint(ledge.seed * 65535.0) * 7919u + params.frameIndex * 104729u + k * 31u;
	if (state.seed != ledge.seed) {
		state.seed = ledge.seed;
		state.rest = mix(20.0, 45.0, hash11(seed + 13u));
	}

	state.rest = max(state.rest - params.frameTime, 0.0);
	if (snowCollapseAllowed(params) == true) {
		float rim = min(kCornerRim, ledge.frame.z * 0.5);
		float leftLoad = float(stats[kCornerStats + 2u * k]) * kGrainArea / rim;
		float rightLoad = float(stats[kCornerStats + 2u * k + 1u]) * kGrainArea / rim;
		if (state.rest <= 0.0 && ledge.frame.z >= kCornerMinimumWidth && max(leftLoad, rightLoad) >= kCornerLoad) {
			// The corner that carries more breaks, and only a part of it: the rest stays and can get loaded again.
			bool isRightEnd = (rightLoad > leftLoad);
			float halfWidth = mix(16.0, 24.0, hash11(seed + 9u));
			float reach = halfWidth * mix(0.6, 1.0, hash11(seed + 8u));
			float leftEdge = ledge.frame.x + ledge.delta.x;
			release.centerX = (isRightEnd ? leftEdge + ledge.frame.z - reach : leftEdge + reach);
			release.halfWidth = halfWidth;
			release.direction = (isRightEnd ? 1.0 : -1.0);
			release.duration = mix(3.0, 5.0, hash11(seed + 10u));
			release.part = mix(0.5, 0.9, hash11(seed + 14u));
			state.rest = mix(30.0, 90.0, hash11(seed + 12u));
		}
	}
	states[k] = state;
	releases[k] = release;
}

kernel void grainPredict(uint id [[thread_position_in_grid]], device Grain *grains [[buffer(kSlotGrains)]], device float2 *predicted [[buffer(kSlotPredicted)]], device atomic_uint *gridCounts [[buffer(kSlotGridCounts)]], device uint *gridIndices [[buffer(kSlotGridIndices)]], constant GrainParams &params [[buffer(kSlotParams)]], device const Ledge *ledges [[buffer(kSlotLedges)]]) {
	if (id >= params.capacity) {
		return;
	}
	Grain grain = grains[id];
	if (grain.alive != 1) {
		predicted[id] = grain.position;
		return;
	}

	float dt = params.stepTime;
	float fraction = float(params.substepIndex) / float(params.substepCount);

	// A grain that was shaken off touches no ledge. Any other grain can touch a ledge again when it is out of it.
	uint mask = grain.ignoreMask;
	if (grain.drag < 0.0) {
		mask = 0xFFFFFFFFu;
		grain.ignoreMask = mask;
	} else if (mask != 0u) {
		for (uint k = 0; k < params.ledgeCount; k++) {
			if ((mask & (1u << k)) == 0u) {
				continue;
			}
			float2 normal;
			float distance = (ledges[k].frame.z > 0.0) ? signedDistance(grain.position, ledgeRect(ledges[k], fraction), ledges[k].cornerRadius, normal) : 1000.0;
			if (distance > kRadius + 2.0) {
				mask &= ~(1u << k);
			}
		}
		grain.ignoreMask = mask;
	}

	// Snow that rests on a surface moves with the surface, whatever the distance.
	if (grain.anchor != 0u && grain.anchor <= params.ledgeCount) {
		grain.position += ledges[grain.anchor - 1u].delta / float(params.substepCount);
	}

	float2 acceleration = params.gravityDirection * kGravity;
	if (grain.releaseAge >= 0.0) {
		float progress = grain.releaseAge / grain.releaseDuration;
		float2 tangent = float2(params.gravityDirection.y, -params.gravityDirection.x);
		// The push only works while the snow is on a surface. Snow that is in the air has left the surface, and falls down.
		float contact = 0.0;
		for (uint k = 0; k < params.ledgeCount; k++) {
			if ((grain.ignoreMask & (1u << k)) != 0u || ledges[k].frame.z <= 0.0) {
				continue;
			}
			float2 normal;
			float distance = signedDistance(grain.position, ledgeRect(ledges[k], fraction), ledges[k].cornerRadius, normal);
			contact = max(contact, 1.0 - smoothstep(2.0, 6.0, distance));
		}
		acceleration += tangent * grain.releaseDirection * kReleasePush * smoothstep(0.1, 0.7, progress) * contact;
	}
	if (grain.patch > 0.0) {
		// Snow that came loose is stirred by the air, so a falling clump spreads out and crumbles.
		uint noiseSeed = id * 747796405u + uint(params.time * 240.0) * 2891336453u + params.substepIndex * 12345u;
		float2 noise = float2(hash11(noiseSeed), hash11(noiseSeed ^ 0x9E3779B9u)) - 0.5;
		acceleration += noise * 2.0 * kTurbulence;
	}
	float drag = (grain.drag < 0.0 ? -0.5 * grain.drag : grain.drag);
	grain.velocity = (grain.velocity + acceleration * dt) / (1.0 + drag * dt);
	float speed = length(grain.velocity);
	if (speed > 1200.0) {
		grain.velocity *= 1200.0 / speed;
	}
	float2 point = grain.position + grain.velocity * dt;
	predicted[id] = point;
	grains[id] = grain;

	if (point.x >= 0.0 && point.y >= 0.0 && point.x < params.viewSize.x && point.y < params.viewSize.y) {
		uint cellX = min(uint(point.x / kCellSize), params.gridWidth - 1);
		uint cellY = min(uint(point.y / kCellSize), params.gridHeight - 1);
		uint cell = cellY * params.gridWidth + cellX;
		uint count = atomic_fetch_add_explicit(&gridCounts[cell], 1, memory_order_relaxed);
		if (count < kBucketSize) {
			gridIndices[cell * kBucketSize + count] = id;
		}
	}
}

kernel void grainSolve(uint id [[thread_position_in_grid]], device Grain *grains [[buffer(kSlotGrains)]], const device float2 *predictedIn [[buffer(kSlotPredicted)]], device float2 *predictedOut [[buffer(kSlotPredictedOut)]], const device uint *gridCounts [[buffer(kSlotGridCounts)]], const device uint *gridIndices [[buffer(kSlotGridIndices)]], constant GrainParams &params [[buffer(kSlotParams)]], device const Ledge *ledges [[buffer(kSlotLedges)]]) {
	if (id >= params.capacity) {
		return;
	}
	float2 x = predictedIn[id];
	Grain grain = grains[id];
	if (grain.alive != 1) {
		predictedOut[id] = x;
		return;
	}

	float dt = params.stepTime;
	float r = kRadius;
	float contactDistance = 2.0 * r;
	float reach = contactDistance * 1.8;
	float2 start = grain.position;
	float myHold = holdAmount(grain);

	// A grain that just landed is loose for a short time: it rolls and spreads over a flat surface, and it sets after that. On a slope it sets at once, so it does not slide off.
	float fresh = 1.0 - smoothstep(1.2, 2.8, grain.age);
	if (fresh > 0.0) {
		float flatness = 1.0;
		for (uint k = 0; k < params.ledgeCount; k++) {
			Ledge ledge = ledges[k];
			if (ledge.frame.z <= 0.0 || touches(grain, k) == false) {
				continue;
			}
			float2 surfaceNormal;
			float surfaceDistance = signedDistance(x, float4(ledge.frame.xy + ledge.delta, ledge.frame.zw), ledge.cornerRadius, surfaceNormal);
			if (surfaceDistance < kRadius + 3.0) {
				flatness = min(flatness, smoothstep(0.78, 0.96, -dot(surfaceNormal, params.gravityDirection)));
			}
		}
		fresh *= flatness;
	}
	float spreadRange = contactDistance * 1.8;
	float2 pushSum = float2(0.0);
	float pushCount = 0.0;
	float2 pullSum = float2(0.0);
	float2 frictionSum = float2(0.0);
	float2 spreadSum = float2(0.0);

	int2 cell = int2(floor(x / kCellSize));
	for (int offsetY = -1; offsetY <= 1; offsetY++) {
		for (int offsetX = -1; offsetX <= 1; offsetX++) {
			int cellX = cell.x + offsetX;
			int cellY = cell.y + offsetY;
			if (cellX < 0 || cellY < 0 || cellX >= int(params.gridWidth) || cellY >= int(params.gridHeight)) {
				continue;
			}
			uint cellIndex = uint(cellY) * params.gridWidth + uint(cellX);
			uint count = min(gridCounts[cellIndex], kBucketSize);
			for (uint n = 0; n < count; n++) {
				uint j = gridIndices[cellIndex * kBucketSize + n];
				if (j == id) {
					continue;
				}
				float2 delta = x - predictedIn[j];
				float squaredDistance = dot(delta, delta);
				if (squaredDistance >= reach * reach || squaredDistance < 0.00000001) {
					continue;
				}

				float distance = sqrt(squaredDistance);
				float2 direction = delta / distance;
				Grain other = grains[j];
				// Grains that are not released together do not hold each other.
				float bond = 1.0 - abs(myHold - holdAmount(other));
				// Loose clumps do not hold on to each other or to the pile, and snow that moves fast crumbles.
				if (grain.patch != other.patch) {
					bond *= 0.08;
				}
				bond *= clamp(1.0 - length(grain.velocity) / 450.0, 0.2, 1.0);
				float otherFresh = 1.0 - smoothstep(1.2, 2.8, other.age);
				float looseness = 1.0 - 0.95 * max(fresh, otherFresh);
				if (fresh > 0.0 && distance < spreadRange) {
					spreadSum += direction * (spreadRange - distance) * fresh;
				}
				if (distance < contactDistance) {
					float overlap = contactDistance - distance;
					pushSum += direction * (overlap * 0.5);
					pushCount += 1.0;

					float2 relative = (x - start) - (predictedIn[j] - other.position);
					float2 tangential = relative - direction * dot(relative, direction);
					float length = sqrt(dot(tangential, tangential));
					if (length > 0.000001) {
						float limit = (kFriction * overlap + kShear * dt * dt) * bond * looseness;
						frictionSum -= 0.5 * tangential * min(1.0, limit / length);
					}
				} else if (distance < contactDistance * 1.25) {
					pullSum -= direction * (distance - contactDistance) * 0.5 * kCohesion * bond * looseness;
				}
			}
		}
	}

	x += pushSum / max(1.0, pushCount * kPushStiffness);
	x += pullSum;
	x += frictionSum;
	x += spreadSum * kSpread;

	float fraction = float(params.substepIndex + 1) / float(params.substepCount);
	float iterationShare = 1.0 / float(params.iterations);
	for (uint k = 0; k < params.ledgeCount; k++) {
		Ledge ledge = ledges[k];
		if (ledge.frame.z <= 0.0 || touches(grain, k) == false) {
			continue;
		}

		float2 normal;
		float gap = signedDistance(x, ledgeRect(ledge, fraction), ledge.cornerRadius, normal) - r;
		// Snow sticks to the top and the sides of a surface, and not to its underside.
		float facing = dot(normal, params.gravityDirection);
		float patch = hash11(uint(max(floor(x.x / 34.0) + 8.0, 0.0)) * 131u + k * 7919u + 5u);
		float stickiness = 0.6 + 0.8 * mix(patch, grain.seed, 0.2);
		float adhesionShare = clamp((-facing + 0.02) / 0.5, 0.0, 1.0) * myHold * stickiness;
		// A grain that goes along with the surface has already moved with it, in grainPredict.
		float2 ledgeStep = (grain.anchor == k + 1u ? float2(0.0) : ledge.velocity * dt);
		if (gap < 0.0) {
			x += normal * (-gap);
			float2 relative = (x - start) - ledgeStep;
			float2 tangential = relative - normal * dot(relative, normal);
			float length = sqrt(dot(tangential, tangential));
			float capacity = kLedgeFriction * (-gap) * myHold * (1.0 - 0.7 * fresh) + kAdhesion * dt * dt * adhesionShare * iterationShare * (1.0 - 0.5 * fresh);
			if (length > 0.000001) {
				x -= tangential * min(1.0, capacity / length);
			}
		} else if (gap < kAdhesionRange) {
			float2 relative = (x - start) - ledgeStep;
			float2 tangential = relative - normal * dot(relative, normal);
			float length = sqrt(dot(tangential, tangential));
			float closeness = 1.0 - gap / kAdhesionRange;
			float capacity = kAdhesion * dt * dt * adhesionShare * closeness * iterationShare;
			if (length > 0.000001) {
				x -= tangential * min(1.0, capacity / length);
			}
		}
	}
	predictedOut[id] = x;
}

kernel void grainFinalize(uint id [[thread_position_in_grid]], device Grain *grains [[buffer(kSlotGrains)]], const device float2 *predicted [[buffer(kSlotPredicted)]], device atomic_uint *gridCounts [[buffer(kSlotGridCounts)]], device uint *freeList [[buffer(kSlotFreeList)]], device atomic_uint *freeCount [[buffer(kSlotFreeCount)]], constant GrainParams &params [[buffer(kSlotParams)]], device const Ledge *ledges [[buffer(kSlotLedges)]]) {
	if (id < params.gridWidth * params.gridHeight) {
		atomic_store_explicit(&gridCounts[id], 0, memory_order_relaxed);
	}
	if (id >= params.capacity) {
		return;
	}
	Grain grain = grains[id];
	if (grain.alive != 1) {
		return;
	}

	float2 point = predicted[id];
	float2 velocity = (point - grain.position) / params.stepTime;
	float speed = length(velocity);
	if (speed < 0.5) {
		velocity *= kDamping;
	}
	if (speed < 30.0) {
		grain.patch = 0.0;
	}
	grain.velocity = velocity;
	grain.position = point;
	grain.age += params.stepTime;

	// A grain rests on the surface that it lies on, and stays with it until it is far away from it. A grain that was kicked or released flies: it holds on to no surface, and touches all of them.
	bool isFlying = (grain.fade > 0.0 || grain.releaseAge >= 0.0);
	float anchorFraction = float(params.substepIndex + 1) / float(params.substepCount);
	bool staysAnchored = false;
	if (grain.anchor != 0u && grain.anchor <= params.ledgeCount && ledges[grain.anchor - 1u].frame.z > 0.0 && (grain.ignoreMask & (1u << (grain.anchor - 1u))) == 0u) {
		float2 normal;
		Ledge anchorLedge = ledges[grain.anchor - 1u];
		staysAnchored = signedDistance(point, ledgeRect(anchorLedge, anchorFraction), anchorLedge.cornerRadius, normal) < kAnchorReach && isFlying == false;
	}
	if (staysAnchored == false) {
		grain.anchor = 0u;
		float bestCarry = 0.5;
		for (uint k = 0; k < params.ledgeCount; k++) {
			float carry = ((grain.ignoreMask & (1u << k)) == 0u && isFlying == false ? carryAmount(point, ledges[k], anchorFraction, params) : 0.0);
			if (carry > bestCarry) {
				bestCarry = carry;
				grain.anchor = k + 1u;
			}
		}
	}
	// A grain that rests on a surface can be inside another surface, like snow that a surface carried through it. It ignores that surface until it is out of it.
	if (grain.anchor != 0u) {
		grain.ignoreMask |= touchedLedgesMask(point, ledges, params) & ~(1u << (grain.anchor - 1u));
	}

	bool isGone = (grain.age < 0.0 || point.y > params.viewSize.y + 80.0 || point.x < -80.0 || point.x > params.viewSize.x + 80.0 || point.y < -400.0 || isnan(point.x) || isnan(point.y));
	if (isGone == true) {
		grain.alive = 0;
		uint slot = atomic_fetch_add_explicit(freeCount, 1, memory_order_relaxed);
		if (slot < params.capacity) {
			freeList[slot] = id;
		}
	}
	grains[id] = grain;
}

// MARK: Drawing

constant float kSplatRadius = kRadius * 7.7;
constant float kFieldScale = \(fieldScale);
constant float kThreshold = 0.7;
constant float kBump = 0.5;
constant float kNormalStep = 3.0;
constant float kStretch = 1.6;
constant float2 kLightDirection = float2(-0.45, -0.75);
constant float2 kShadowOffset = float2(0.4, 1.8);

struct SplatOut {
	float4 position [[position]];
	float2 local;
	float strength;
};

vertex SplatOut splatVertex(uint vertexID [[vertex_id]], uint instanceID [[instance_id]], const device Grain *grains [[buffer(0)]], constant RenderUniforms &uniforms [[buffer(1)]]) {
	Grain grain = grains[instanceID];
	SplatOut out;
	out.local = float2(0.0);
	out.strength = 0.0;
	if (grain.alive != 1) {
		out.position = float4(2.0, 2.0, 0.0, 1.0);
		return out;
	}
	float2 corner = float2((vertexID & 1) != 0 ? 1.0 : -1.0, (vertexID & 2) != 0 ? 1.0 : -1.0);
	// Grains are a little wider along the surface than they are high, so grains next to each other flow together into a low layer.
	float2 along = float2(uniforms.gravityDirection.y, -uniforms.gravityDirection.x);
	float2 point = grain.position + along * (corner.x * kSplatRadius * kStretch) + uniforms.gravityDirection * (corner.y * kSplatRadius);
	out.position = float4(point.x / uniforms.viewSize.x * 2.0 - 1.0, 1.0 - point.y / uniforms.viewSize.y * 2.0, 0.0, 1.0);
	out.local = corner;
	out.strength = smoothstep(0.0, 0.3, grain.age) * smoothstep(0.0, 1.0, 1.0 + min(grain.fade, 0.0) / kFadeInDuration);
	return out;
}

fragment float4 splatFragment(SplatOut in [[stage_in]]) {
	float squaredDistance = dot(in.local, in.local);
	if (squaredDistance >= 1.0) {
		discard_fragment();
	}
	float falloff = 1.0 - squaredDistance;
	return float4(falloff * falloff * falloff * in.strength, 0.0, 0.0, 0.0);
}

struct ShadeOut {
	float4 position [[position]];
	float2 uv;
};

vertex ShadeOut shadeVertex(uint vertexID [[vertex_id]]) {
	float2 corner = float2(vertexID == 1 ? 3.0 : -1.0, vertexID == 2 ? 3.0 : -1.0);
	ShadeOut out;
	out.position = float4(corner, 0.0, 1.0);
	out.uv = float2((corner.x + 1.0) * 0.5, (1.0 - corner.y) * 0.5);
	return out;
}

fragment float4 shadeFragment(ShadeOut in [[stage_in]], texture2d<float> field [[texture(0)]], constant RenderUniforms &uniforms [[buffer(0)]]) {
	constexpr sampler fieldSampler(filter::linear, address::clamp_to_edge);
	float2 texel = 1.0 / float2(field.get_width(), field.get_height());
	float2 uv = in.uv;
	float value = field.sample(fieldSampler, uv).r;
	float threshold = kThreshold;

	float2 step = texel * kNormalStep;
	float right = field.sample(fieldSampler, uv + float2(step.x, 0.0)).r;
	float left = field.sample(fieldSampler, uv - float2(step.x, 0.0)).r;
	float below = field.sample(fieldSampler, uv + float2(0.0, step.y)).r;
	float above = field.sample(fieldSampler, uv - float2(0.0, step.y)).r;
	float2 gradient = float2(right - left, below - above) * 0.5 / kNormalStep * kFieldScale;

	float edgeWidth = max(length(gradient) / kFieldScale * 0.9, 0.015);
	float coverage = smoothstep(threshold - edgeWidth, threshold + edgeWidth, value);

	float2 shadowUV = uv - kShadowOffset / uniforms.viewSize;
	float shadowValue = field.sample(fieldSampler, shadowUV).r;
	float shadow = smoothstep(threshold * 0.35, threshold * 1.1, shadowValue) * uniforms.shadowColor.a;

	float depth = clamp((value - threshold) / (threshold * 2.2), 0.0, 1.0);
	float3 normal = normalize(float3(-gradient * kBump, 1.0));
	float3 light = normalize(float3(kLightDirection, 0.8));
	float lit = clamp(dot(normal, light), 0.0, 1.0);
	float brightness = mix(0.35, 1.0, smoothstep(0.35, 0.95, lit));
	brightness = mix(brightness, 1.0, depth * 0.35);
	float3 color = mix(uniforms.shadeColor.rgb, uniforms.snowColor.rgb, brightness);

	float snowAlpha = coverage * uniforms.opacity;
	float shadowAlpha = shadow * (1.0 - coverage) * uniforms.opacity;
	float3 premultiplied = color * snowAlpha + uniforms.shadowColor.rgb * shadowAlpha;
	return float4(premultiplied, snowAlpha + shadowAlpha);
}

// MARK: Flakes

struct FlakeOut {
	float4 position [[position]];
	float2 local;
	float radius;
	float alpha;
};

vertex FlakeOut flakeVertex(uint vertexID [[vertex_id]], uint instanceID [[instance_id]], const device Flake *flakes [[buffer(0)]], constant RenderUniforms &uniforms [[buffer(1)]]) {
	Flake flake = flakes[instanceID];
	FlakeOut out;
	out.local = float2(0.0);
	out.radius = 0.0;
	out.alpha = 0.0;
	if (flake.alive == 0) {
		out.position = float4(2.0, 2.0, 0.0, 1.0);
		return out;
	}

	float speed = max(length(flake.velocity), 0.0001);
	float2 direction = flake.velocity / speed;
	float2 sideways = float2(-direction.y, direction.x);
	float2 center = flake.position + sideways * (flake.swayAmplitude * sin(flake.swayFrequency * flake.age + flake.swayPhase));
	float2 corner = float2((vertexID & 1) != 0 ? 1.0 : -1.0, (vertexID & 2) != 0 ? 1.0 : -1.0);
	float2 local = corner * (flake.radius + 1.0);
	float2 point = center + local;
	out.position = float4(point.x / uniforms.viewSize.x * 2.0 - 1.0, 1.0 - point.y / uniforms.viewSize.y * 2.0, 0.0, 1.0);
	out.local = local;
	out.radius = flake.radius;
	out.alpha = flake.alpha * smoothstep(-0.5, 0.0, flake.age);
	return out;
}

fragment float4 flakeFragment(FlakeOut in [[stage_in]], constant RenderUniforms &uniforms [[buffer(1)]]) {
	float distance = length(in.local);
	float edge = max(fwidth(distance), 0.0001);
	float coverage = 1.0 - smoothstep(in.radius - edge, in.radius + edge, distance);
	float ring = smoothstep(in.radius - 0.7 - edge, in.radius - 0.2, distance);
	float3 color = mix(uniforms.snowColor.rgb, uniforms.shadeColor.rgb, ring * 0.7);
	float alpha = coverage * in.alpha * uniforms.opacity;
	return float4(color * alpha, alpha);
}
"""
}

// MARK: - What Swift gives the shaders

struct SnowParams {
	var viewSize = SIMD2<Float>()
	var gravityDirection = SIMD2<Float>()
	var stepTime = Float()
	var frameTime = Float()
	var time = Float()
	var isDissolving = Float()
	var flakeCount = Float()
	var capacity = UInt32()
	var flakeCapacity = UInt32()
	var ledgeCount = UInt32()
	var gridWidth = UInt32()
	var gridHeight = UInt32()
	var clearIgnoreMask = UInt32()
	var killMask = UInt32()
	var substepIndex = UInt32()
	var substepCount = UInt32()
	var iterations = UInt32()
	var frameIndex = UInt32()
	var touchCount = UInt32()
	var tapCount = UInt32()
	var tabBarMinY = Float()
	var tabBarSlot = UInt32()
	var shakeAge = Float()
	var shakeKick = Float()
	var handsOver = Float()
	var handOverOrigin = SIMD2<Float>()
	var handOverThickness = Float()
	var scrollVelocity = SIMD2<Float>()
}

struct SnowLedgeInput {
	var frame = SIMD4<Float>()
	var cornerRadius = Float()
	var seed = Float()
	var isDormant = Float()
}

struct SnowTouch {
	var from = SIMD2<Float>()
	var to = SIMD2<Float>()
	var velocity = SIMD2<Float>()
}

struct SnowTap {
	var position = SIMD2<Float>()
	var strength = Float()
}

struct SnowRenderUniforms {
	var viewSize = SIMD2<Float>()
	var opacity = Float()
	var snowColor = SIMD4<Float>()
	var shadeColor = SIMD4<Float>()
	var shadowColor = SIMD4<Float>()
	var gravityDirection = SIMD2<Float>()
}
