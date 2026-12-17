Paths
---

A path is a sequence of line segments or curves joined end-to-end. The points of the path can be positioned anywhere in 3D space, and the path can be open-ended or closed.

Paths are not typically used directly as part of a scene (except possibly for something like a thin rope or antenna), but they can be used to define the contours or profile of a 3D shape (see [builders](builders.md) for details).

Closed paths on the same plane can be combined using [CSG path operations](csg.md#path-operations). You can also use [subscripting](expressions.md#subscripting) to slice or subdivide a path, or [loop over individual path points](control-flow.md#looping-over-paths).

## Points

As with the [polygons](meshes.md#polygons-and-points) in a mesh, you define a path using a series of points. A path must have at least two points to be visible. The following path defines a short, horizontal line along the X axis.

```swift
path {
    point -1 0
    point 1 0
}
```

![Line](../../images/line.png)

In the above example we used the `point` command, which creates a path point. You can specify the point using a [tuple](literals.md#vectors-and-tuples) of up to three coordinates for the X, Y and Z coordinates. Most paths that you create in practice will be 2D, so if you only provide two coordinates the Z value defaults to zero.

You can also create a point using [block syntax](blocks.md), which is useful if you want to set members such as `color` explicitly:

```swift
define startPoint point {
    position -1 0
    color red
}

path {
    startPoint
    point 1 0
}
```

Paths can be open or closed (meaning that the points form an unbroken loop). To create a closed path, the first and last point must have the same position. The following path has four points, but it actually describes a triangle rather than a quadrilateral, because the first and last points are the same:

```swift
path {
    point 0 1
    point -1 -1
    point 1 -1
    point 0 1
}
```

![Triangle](../../images/triangle.png)

## Length

Set `length` inside a `path` block to scale the path uniformly to a total length:

```swift
path {
    length 5
    point 0 0
    point 1 0
    point 1 1
}
```

The length includes all segments and curves, excluding gaps between subpaths. Scaling is relative to the origin, before the path's `orientation` and `position` are applied. You cannot set both `length` and `size` in the same path block.

## Curves

Points are great for defining polygonal shapes, but what about curves?

Curves in ShapeScript are typically created using [quadratic Béziers](https://en.wikipedia.org/wiki/Bézier_curve). A quadratic Bézier is defined by two end-points and a control point.

The curve passes through the end-points, but does not pass through the control point. Instead, the control point defines the point of intersection for the tangents of the curve as it passes through the end-points. This sounds complicated, but it's quite straightforward to use in practice.

To create a smooth curve, use the `point` command to define end points, and the `curve` command to define control points. For example, the following creates a smooth arc:

```swift
path {
    point -1 -1
    curve 0 1
    point 1 -1
}
```

![Arc](../../images/arc.png)

You may notice that this "smooth" arc is not actually very smooth. Just as [3D meshes](meshes.md) are constructed from flat polygons, curves are approximated using straight lines. You can adjust the smoothness of curves in a path using the `detail` command:

```swift
path {
    detail 99
    point -1 -1
    curve 0 1
    point 1 -1
}
```

![Smooth arc](../../images/smooth-arc.png)

Within a `path` block, each `detail` command applies to the curved points that follow it, up to the next `detail` command. Curved points before the first command use the detail from the enclosing scope:

```swift
path {
    point 0 0
    detail 64
    curve 1 2
    detail 16
    curve 3 -2
    point 4 0
}
```

![Variable detail curve](../../images/variable-detail-curve.png)

If multiple `curve` commands (control points) are used in sequence, an end-point will be interpolated at the mid-point between them. This allows you to easily create complex curves such as the "S" shape above.

You can also create closed paths entirely using `curve` points. Eight `curve` points arranged in an octagon can closely approximate a circle (the ninth point is just a duplicate of the first, to close the path):

```swift
path {
    curve -0.414 1
    curve 0.414 1
    curve 1 0.414
    curve 1 -0.414
    curve 0.414 -1
    curve -0.414 -1
    curve -1 -0.414
    curve -1 0.414
    curve -0.414 1
}
```

![Circle](../../images/octocircle.png)

## Arcs

Arcs created by Bézier curves can approximate a circle, but not perfectly. If you need a precisely circular curve, you can use the `arc` command:

```swift
arc {
    angle 0.5
}
```

The `angle` option defines the angular span of the arc, starting clockwise from the Y axis. The angle is measured in *half-turns* (as explained in the [Transforms](transforms.md#orientation) section) so the `0.5` in the example above produces a quarter circle:

![Quarter Circle](../../images/quarter-circle.png)

To adjust the starting angle, you can use the [orientation option](transforms.md#orientation) or [rotate command](transforms.md#relative-transforms) as you would for any other shape. The following creates an arc from -45 degrees to +90 degrees:

```swift
arc {
    orientation -0.25
    angle 0.75
}
```

Arcs have a default radius of 0.5 units. You can increase or decrease this using the `size` option:

```swift
arc {
    size 2 // radius of 1 unit (0.5 * 2)
}
```

Arcs can be used in conjunction with individual path points or other arcs to make more complex shapes. The following creates a slab with curved corners:

```swift
extrude path {
    // left arc
    arc {
        angle -0.5
    }
    // bottom-left corner
    point -0.5 0
    // bottom-right corner
    point 1.5 0
    // right arc
    arc {
        position 1 0
        orientation 0.5
        angle -0.5
    }
    // close path with smooth join
    curve 0 0.5
}
```

![Curved slab](../../images/curved-slab.png)

## Circles

If you need a complete circle, there's an even simpler way than using `arc`, which is to use the `circle` command:

```swift
circle
```

Like the `sphere` primitive, the `circle` path has a default diameter of 1 unit, and its smoothness is controlled by the current `detail` setting, but these can both be overridden by passing explicit `size` and `detail` options:

```swift
circle {
    size 2
    detail 64
}
```

## Rectangles

To create a square or rectangle you can use the `square` command:

```swift
square
```

Like `circle`, `square` accepts a `size` option. The following will create a rectangle exactly twice as wide as it is tall:

```swift
square {
    size 2 1
}
```

![Rectangle](../../images/rectangle.png)

You can even create a rectangle with rounded corners using the `roundrect` command:

```swift
roundrect
```

In addition to `size`, `roundrect` also accepts a `radius` option, which controls the corner radius as a proportion of its size. If the size is non-uniform, the radius is proportional to the smallest dimension. For example, a radius of `0.25` is one quarter of the rectangle's smallest dimension:

```swift
roundrect {
    size 1
    radius 0.25
}
```

![Roundrect](../../images/roundrect.png)

## Regular Polygons

When used outside of a `mesh`, the `polygon` command can be used to create a regular polygon. The following creates a pentagon:

```swift
polygon {
    sides 5
}
```

![Pentagon](../../images/pentagon.png)

The output for this is similar to using the `circle` command with a specific detail value:

```swift
circle {
    detail 5
}
```

The difference is only apparent if you extrude the result, because in the circle's case the extruded sides are [smoothed](options.md#smoothing) by default, whereas for the polygon they are sharply defined:

```swift
extrude polygon {
    position -1
    sides 6
}

extrude circle {
    position 1
    detail 6
}
```

![Polygon vs circle](../../images/polygon-vs-circle.png)

## Procedural Paths

The `circle` command is fine for creating complete circles, but what if you want a circular arc or semicircle? Calculating the Bézier control points for that manually would be tedious, so this is where the power of ShapeScript's procedural logic comes in handy.

To create a path procedurally, you can use a [for loop](control-flow.md#loops) along with [relative transform commands](transforms.md#relative-transforms) such as `rotate`. For example, the following code generates a semicircle:

```swift
path {
    for 0 to 8 {
        curve 0 1
        rotate 1 / 8
    }
}
```

![Semicircle](../../images/semicircle.png)

## Nested Paths

A path can be formed from multiple distinct sub-paths. To add additional sub-paths, you can nest a `path` command inside another one (or any other command that returns a path). The following code creates a path made up of two overlapping circles:

```swift
path {
    circle
    translate 0.5
    scale 0.5
    circle
}
```

![Overlapping Circles](../../images/overlapping-circles.png)

## Fill Rule

Set `fillrule` inside a `path` block to control how its contours are filled. `evenOdd` alternates between filled regions and holes as contours nest. `nonZero` uses the contour directions. With `nonZero`, a nested contour with the same direction stays filled, and reversing it makes a hole. Use `default` to select the usual behavior for the operation.

```swift
fill path {
    fillrule evenOdd
    square { size 4 }
    square { size 2 }
}
```

You can qualify a case as `windingRule.evenOdd` or read the rule from a path using its `.fillrule` member.

## Path Colors

Paths cannot currently be textured, but they inherit the current [material color](materials.md#color). Color can also be applied to individual points within a path. When neighboring path points have different colors applied, the color will be smoothly interpolated between them, creating a gradient:

```swift
path {
    color red
    point 0 1
    color green
    point -1 -1
    color blue
    point 1 -1
}
```

![Path colors](../../images/path-colors.png)

## Point Orientation

Points belonging to a path have an `orientation` property that can be used to align other shapes with the path. You can use `point.position` to place a shape on the path and `point.orientation` to match the orientation of the path at that point.

In this example, we build an arrow pointing along the Y axis, then place a copy at each point of a circle:

```swift
define arrow {
    cylinder {
        size 0.33 1
    }
    cone {
        position 0 1
    }
}

for point in circle.points {
    arrow {
        size 0.08
        position point.position
        orientation point.orientation
    }
}
```

![Arrows pointing outwards around a circle](../../images/path-arrows-outwards.png)

The arrows point outwards because the path orientation aligns their Y axis with the circle's outward normal. To make them point along the tangent instead, multiply `point.orientation` by a 90-degree rotation around the arrow's X axis. Angles are measured in [half-turns](transforms.md#orientation), so 90 degrees is `0.5`:

```swift
for point in circle.points {
    arrow {
        size 0.08
        position point.position
        orientation point.orientation * (0 0 0.5)
    }
}
```

![Arrows pointing along the tangent of a circle](../../images/path-arrows-tangent.png)

## SVG Paths

[Scalable Vector Graphics (SVG)](https://en.wikipedia.org/wiki/Scalable_Vector_Graphics) is a popular standard for defining vector graphics. SVG is a fairly complex XML-based format, but a subset of the SVG standard defines a simple text-based [path syntax](https://www.w3.org/TR/SVG11/paths.html#PathData) that uses a series of single-character instructions, each followed by one or more coordinates to define a path. For example, the following SVG path code defines a triangle:

```svg
<path d="M 100 100 L 300 100 L 200 300 z"/>
```

You can use this syntax in ShapeScript by taking just the `d` attribute from the path and passing it to the `svgpath` command, as follows:

```swift
fill svgpath "M 100 100 L 300 100 L 200 300 z"
```

You can fill or extrude an `svgpath` and adjust its size, position, etc. as follows:

```swift
fill svgpath {
    size 0.01
    position -2 2
    "M 100 100 L 300 100 L 200 300 z"
}
```

Which produces the following output:

![SVG Triangle](../../images/svgpath.png)

**Note:** SVG uses a flipped vertical coordinate system relative to that used by ShapeScript. To compensate for this, vertical (Y) coordinates passed to the `svgpath` command are treated as negative.

---
[Index](index.md) | Next: [Text](text.md)
