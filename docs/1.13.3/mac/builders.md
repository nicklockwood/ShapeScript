Builders
---

We explored some basic 3D shape types in the [primitives](primitives.md) section, but the real power of ShapeScript comes from the ability to define custom shapes.

In the [paths](paths.md) section we looked at how to define custom shapes using paths. ShapeScript has a variety of built-in commands for creating 3D shapes from paths, called *builders*:

## Fill

The most basic shape builder is the `fill` command, which creates a filled polygon from a path. Using the pentagon path we defined earlier, we can use `fill` to create a solid pentagon:

```
fill path {
    for 0 to 5 {
        point 0 1
        rotate 2 / 5
    }
}
```

![Filled Pentagon](../../images/filled-pentagon.png)

Unlike a path, a filled shape can have a color and texture, but it has zero thickness.

If a path contains multiple overlapping sub-paths, they will be filled using the [even-odd rule](https://en.wikipedia.org/wiki/Even–odd_rule). For example, the [overlapping circles](paths.md#nested-paths) path would be filled like this:

```swift
fill path {
    circle
    translate 0.5
    scale 0.5
    circle
}
```

![Even-odd Fill](../../images/even-odd-fill.png)

## Extrude

The `extrude` command extrudes a 2D path along the Z axis. The path therefore represents a cross-section of the final shape. The default extrusion distance is 1 unit, but it can be overridden using the `size` option or relative `scale` command (as described in [transforms](transforms.md)).

In the following example, `extrude` is used to create a triangular prism:

```swift
extrude {
    size 1 1 2 // increase extrusion distance to 2 units
    polygon { sides 3 }
}
```

![Prism](../../images/prism.png)

You can also extrude a shape *along* another path using the `along` option. In the following example, a circle is extruded along a rounded rectangle:

```swift
extrude {
    circle
    along roundrect {
        size 5
    }
}
```

![Rounded rectangle with circle cross-section](../../images/roundrect-extrusion.png)

In the following example, we extrude a square cross-section along a 3D path:

```swift
define shape path {
    orientation 0 0 -0.4
    curve 0 1 0.75
    curve -1 0
    curve 0 -1 0.25
    curve 1 0
    curve 1 1
    curve 0 1 0.75
}

extrude {
    square { size 0.1 }
    along shape
}
```

![Tangential extrusion](../../images/tangential-extrusion.png)

Note how the cross-section tilts as it follows the path. Use `alignment axis` to align it with the nearest coordinate axis instead:

```swift
extrude {
    square { size 0.1 }
    along shape
    alignment axis
}
```

![Axis-aligned extrusion](../../images/axis-aligned-extrusion.png)

Axis alignment can make the shape look pinched at bends. Use `alignment tangent` to keep the cross-section perpendicular to the path as it turns. This keeps the thickness more consistent while the cross-section tilts. If alignment is not specified or is set to `default`, ShapeScript chooses the alignment mode automatically based on the `along` path shape.

Use `offset` to shift the sweep relative to its `along` path. The first component moves the start along the path. The sweep follows the remaining part of an open path or a full circuit of a closed path. The second component moves the cross-section sideways and the third moves it out of the path's plane. For example, `offset 0 0.2` moves the cross-section 0.2 units to the left as it follows the path.

To apply a twist along the length of an extruded shape, you can use the `twist` property:

```swift
extrude {
    square
    twist 0.5
}
```

![Twisted extrusion](../../images/twisted-extrusion.png)

Twist uses the same [half-turn](transforms.md#orientation) units as the other rotation commands, so a twist of 0.5 equates to one quarter turn, or 90 degrees.

Applying a twist will automatically increase the number of cross sections in proportion to the current [detail](options.md#detail) level to prevent distortion:

![Twisted extrusion wireframe](../../images/twisted-extrusion-wireframe.png)

You can combine `twist` with the `along` property to twist a curved path:

```swift
extrude {
    square { size 0.2 }
    along circle
    twist 2
}
```

![Twisted circle](../../images/twisted-circle.png)

**Note:** when extruding along a closed path, you should always use a multiple of `2` (i.e. a full rotation) for the `twist` value to avoid an ugly seam:

![Twisted circle seam](../../images/twisted-circle-seam.png)

Sharp corners in the `along` path can introduce a different problem. By default, ShapeScript tries to preserve a crisp corner by extending the adjacent side faces until they meet, but at very tight angles this can produce a long spike at the join:

```swift
extrude {
    square { size 0.2 }
    along path {
        point 0
        point 10
        point 0 1
    }
}
```

![Extreme miter](../../images/extreme-miter.png)

The extended corner is called a [miter](https://en.wikipedia.org/wiki/Miter_joint). To prevent extreme miters, you can set `miterLimit`, which specifies the maximum allowed ratio between the miter length and the extrusion wall thickness. If a corner would exceed that limit, ShapeScript bevels the corner instead. This is the same idea as SVG's [`stroke-miterlimit`](https://developer.mozilla.org/en-US/docs/Web/SVG/Reference/Attribute/stroke-miterlimit):

The default is unlimited, so corners are mitered unless you set a limit. Lower values bevel more corners:

```swift
extrude {
    miterLimit 10
    square { size 0.2 }
    along path {
        point 0
        point 10
        point 0 1
    }
}
```

![Limited miter](../../images/limited-miter.png)

Use `miterLimit none` or `miterLimit infinity` to clear the miter limit again.

`miterLimit` applies along a jointed path, so it has no effect on a simple straight extrusion along the Z axis or an ordinary lathe. You can set it inside an `extrude` block, as above, or set it at the root level and inherit it into later extrusions. The British spelling `mitreLimit` is also accepted.

Use `taper` to scale the profile at the end of an extrusion. You can pass a single scale or set the X and Y scales separately.

```swift
extrude {
    circle
    taper 0.25 0.75
}
```

![Extrusion taper](../../images/extrusion-taper.png)

A scale of `1` keeps the original size along that axis, and `0` collapses it. You can combine `taper` with `twist` and `along`. The scale changes in proportion to the distance along the path. On a closed path, the extrusion joins the two profiles at the seam.

## Lathe

The `lathe` command creates a 3D shape from a 2D path by revolving it around the Y axis.

To use `lathe`, you must first define a suitable path. For example, the following code defines the *profile* (one half of the outline) of a chess piece:

```swift
path {
    curve 0 0.78
    curve -0.15 0.7
    curve -0.15 0.5
    point -0.07 0.45
    curve -0.12 0.2
    point -0.25 0.1
    point -0.25 0
    point 0 0
}
```

![Pawn outline](../../images/pawn-profile.png)

When passed to the `lathe` command, the path creates a solid 3D shape:

```swift
lathe path {
    curve 0 0.78
    curve -0.15 0.7
    curve -0.15 0.5
    point -0.07 0.45
    curve -0.12 0.2
    point -0.25 0.1
    point -0.25 0
    point 0 0
}
```

![Pawn](../../images/pawn.png)

As with other curved shapes such as the `sphere` and `cone`, the smoothness of the lathed surface can be controlled using the `detail` and `smoothing` commands.

The path describing the profile of the lathed shape was in this case open-ended. Since the ends meet at the Y axis anyway, the resultant shape will still be closed. Open paths that do not touch the axis will produce a hollow shape with visible holes.

Lathed paths must lie flat on the XY plane, and  be positioned entirely to one side of the Y axis. Any points on the path with a non-zero Z coordinate will be flattened, and parts of the path that cross the Y axis will be clipped before lathing.

Use `sweep` to set how far the profile turns from the negative X axis.

```swift
lathe {
    square { position -1 0 }
    sweep 0.5
}
```

![Quarter-swept lathe](../../images/quarter-sweep.png)

`sweep` uses [half-turns](transforms.md#orientation), so `0.5` makes a quarter turn. The default of `2` makes a full turn. A negative value sweeps in the opposite direction, and zero produces no swept geometry. Partial sweeps cap both ends of a solid profile. Lathes that use `along` make a full turn.

You can use the `along` option to bend a lathed shape along another path:

```swift
lathe {
    path {
        curve 0 0.78
        curve -0.15 0.7
        curve -0.15 0.5
        point -0.07 0.45
        curve -0.12 0.2
        point -0.25 0.1
        point -0.25 0
        point 0 0
    }
    along path {
        point 0 -0.5
        curve 0 0
        point 0.2 0.5
    }
}
```

![Curved pawn](../../images/curved-pawn.png)

The profile's height is stretched to fit the full length of the `along` path. Cross-sections are generated at the profile points and at positions corresponding to points on the `along` path.

The `offset` property uses the same components as [extrude](#extrude). The sideways and out-of-plane components shift the axis of revolution so each cross-section keeps its radius.

For sharp bends in the `along` path, you can use `miterLimit` as described in the [extrusion section](#extrude).

## Loft

The `loft` command is similar to `extrude`, but instead of taking a single cross-section path and extruding it by a fixed distance, `loft` accepts multiple cross-sections and then joins them together to form a solid shape.

For `loft` to work correctly, the specified paths must *not* all be located on the same plane, otherwise the resultant shape will be flat. You can either provide non-zero Z values for your path points, or use the `translate` command to space out your paths.

For example, the following code produces a prism equivalent to the extrusion example above:

```swift
loft {
    // triangle 1
    polygon { sides 3 }

    translate 0 0 2

    // triangle 2
    polygon { sides 3 }
}
```

You can also apply rotations and scaling between cross sections, to create bends or curves. For example, the following code creates a torus:

```swift
define steps 32
define radius 1 // radius of ring

loft {
    for 0 to steps {
        circle { size 0.25 }
        rotate 0 0 -1/steps
        translate 0 0 (2 * pi * radius / steps)
        rotate 0 0 -1/steps
    }
}
```

![Torus](../../images/torus.png)

However, the real power of the `loft` command comes from the fact that you can use *different* cross-sections, and the resultant surface will be interpolated between them. For example, here is a shape whose cross-section is square at one end and circular at the other:

```swift
loft {
    square
    translate 0 0 1
    circle
}
```

![Loft shape](../../images/loftshape.png)

## Hull

The `hull` command works a bit like `loft`, in that it joins together multiple paths to form a solid surface. Here is the `loft` shape above, implemented using `hull`:

```swift
hull {
    square
    translate 0 0 1
    circle
}
```

![Hull shape](../../images/loftshape.png)

So if `hull` and `loft` are the same, why have a separate command?

The difference is that rather than joining sections together in a tube, `hull` forms a tight *skin* around the outside of all its child shapes, known as a [convex hull](https://en.wikipedia.org/wiki/Convex_hull). To illustrate the difference, here is the `hull` of a star shape, vs a `loft` of the same shape:

![Hull shape](../../images/hull-vs-loft.png)

But the real power of the `hull` command is that it's not limited to operating on paths. Unlike the other builders, you can create a hull around meshes, paths, points, or any combination. For example, here is a hull formed from a cylinder and a point:

```swift
hull {
    cylinder
    point 1 0 0
}
```

![Hull shape](../../images/hull.png)

This allows for a lot of interesting shapes that would be hard to create using the other commands.

You might notice some odd stripes on the surface near the lip of the cylinder. As you may recall from the [detail](options.md#detail) section, curved surfaces in ShapeScript are actually formed from straight-edged polygons, with lighting used to make them appear smooth.

When creating a hull from different shapes, the resultant [surface normals](https://en.wikipedia.org/wiki/Normal_(geometry)) aren't always what you'd expect, which can result in lighting glitches like this. In some cases you can use the [smoothing](options.md#smoothing) command to smooth out these discrepancies, like so:

```swift
smoothing 0.25
```

![Hull shape](../../images/smoothed-hull.png)

When all inputs are paths or points in the same plane, `hull` returns a path enclosing their convex hull. Paths may be open or closed, and may be mixed with individual points. Use `fill` or `extrude` to turn the resulting outline into a surface or solid. Collinear inputs produce an open path between their extreme points. Inputs spanning different planes, or including meshes, continue to produce a mesh.

## Minkowski

The `minkowski` command performs [Minkowski Addition](https://en.wikipedia.org/wiki/Minkowski_addition) on two or more shapes. The Minkowski sum of a circle and square is a rounded rectangle path:

```swift
minkowski {
    circle
    square
}
```

![Minkowski sum](../../images/roundrect.png)

Like the `hull` command, `minkowski` works with meshes as well as paths. If either path is filled, the result is a filled mesh surface instead of a path:

```swift
minkowski {
    fill circle
    square
}
```

![Minkowski sum](../../images/minkowski-roundrect.png)

A smaller circle produces an open frame, since the sum of the radii no longer match the width of the square:

```swift
minkowski {
    fill circle { size 0.25 }
    square
}
```

![Minkowski sum](../../images/minkowski-roundrect-frame.png)

We can replace the circle with a sphere to bring the rounded rectangle into the third dimension:

```swift
minkowski {
    sphere { size 0.25 }
    square
}
```

![Minkowski sum](../../images/minkowski-sphere-rect.png)

And if we also replace the square with a cube, we now get a rounded cube instead:

```swift
minkowski {
    sphere { size 0.25 }
    cube
}
```

![Minkowski sum](../../images/rounded-cube.png)

**Note:** Minkowski addition is [commutative](https://en.wikipedia.org/wiki/Commutative_property), meaning that the order of inputs should not affect the result. However, the ShapeScript `minkowski` command can sometimes produce different results when the input includes paths or non-convex meshes due to various optimizations.

For a reusable helper that combines `minkowski` with the [inset](functions.md#geometry) function to create filleted mesh edges, see the [Fillet example](examples.md#fillet).

---
[Index](index.md) | Next: [Constructive Solid Geometry](csg.md)
