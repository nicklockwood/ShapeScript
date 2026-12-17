Import
---

## Scripts

ShapeScript files can get quite large for complicated scenes, and you may find that there are common shapes that you wish to across multiple ShapeScript files. The `import` command can help with both of these problems:

```swift
import "MyShape.shape"
```

Here we've used `import` to load an external ShapeScript file and evaluate it inside the calling script. Any symbols that are defined in the imported file will become available inside the [scope](scope.md) in which it is loaded, and any geometry created by the imported file will be displayed.

You can import the same file several times in the same script, and import statements can appear inside [loops](control-flow.md#loops), [if statements](control-flow.md#if-else) or [blocks](blocks.md). If you don't want the geometry inside an imported file to be displayed immediately, you can place the import inside a [define](symbols.md) statement:

```swift
define ball {
    import "Ball.shape"
}
```

In this way, the loaded shape is bound to a symbol of your choice, and can be used a later point in the script. This approach also prevents any [symbols](symbols.md) defined in the imported script from leaking outside into the calling script's global [scope](scope.md).

**Note:** As with textures, the first time you try to import a file you may see an [access permission](materials.md#access-permission) warning.

## Import Options

Imported ShapeScript files can define [script options](options.md#script-options), which can be overridden by adding a block to the `import` command:

```swift
import "Wheel.shape" {
    radius 2
    color #333333
}
```

The statements inside the import block are option overrides for the imported script. These will override the default values specified in the script itself. For example, if `Wheel.shape` contains:

```swift
option radius 1
option color #000000

cylinder {
    size radius radius 0.25
    color color
}
```

Then the following script imports the wheel twice with different option values:

```swift
import "Wheel.shape" {
    radius 1
    color #222222
}

import "Wheel.shape" {
    radius 2
    color #ff0000
}
```

If an import block supplies an option that the imported file has not declared, ShapeScript will report an error.

## Models

The `import` command is not limited to loading `.shape` files, it can also load 3D models in a variety of standard formats:

Extension             | File Type
:-------------------- | :------------------------------------------------
abc                   | Alembic
csg                   | OpenSCAD Constructive Solid Geometry
dae                   | COLLADA Digital Asset Exchange
obj                   | Wavefront Object
off / coff            | Object File Format
ply                   | Polygon File Format
scn / scnz            | SceneKit Scene
stl / stla            | Stereolithography
svg                   | Scalable Vector Graphics
usd / usdz            | Universal Scene Description

<br/>

Imported models can be used just like imported script files. Importing a model inserts it directly into your scene:

```swift
import "Rocket.obj"
```

Paths beginning with `~/` are resolved relative to your home directory:

```swift
import "~/Desktop/Rocket.obj"
```

Or you can [define a symbol](symbols.md) for the model, to be used later:

```swift
define rocket import "Rocket.obj"
```

Depending on the format, imported models may include their own materials. Uncolored / untextured models can be styled in the normal way by using [material](materials.md) commands:

```swift
define rocket {
    texture "Rocket.png"
    import "Rocket.obj"
}
```

Imported model materials are preserved unless explicitly overridden. A ShapeScript color replaces the entire base color, including alpha, across all imported materials and vertex colors. A texture replaces the previous base color. Other material properties are preserved unless overridden.

ShapeScript joins small cracks caused by rounding errors. Open surfaces with consistent face directions receive backfaces while retaining their visible openings. See [Watertightness](meshes.md#watertightness) for how this affects CSG and 3D printing.

### Named Geometry

Append `#name` to a ShapeScript or model filename to import just the geometry with that name:

```swift
import "Assembly.shape#wheel"
import "Assembly.obj#wheel"
```

In ShapeScript files, fragments select geometry named with the `name` property, rather than script variables. The complete script is evaluated, including its imports and options, before selection. Only the selected geometry is added to the calling scene, and the imported script's symbols remain local to that import.

Model fragments select named objects or groups. OBJ object and group names are preserved. Other model formats depend on the names provided by their importer. Formats that don't support named geometry, such as STL, cannot provide a matching fragment.

The selected geometry retains its descendants, materials and position in the original scene. Ancestor transforms are applied without including the ancestor groups. Referencing an unknown or ambiguous/duplicate name produces an error. Names containing spaces or special characters can be percent-encoded, for example `#front%20wheel`.

To select named elements from a geometry value after import, use [named geometry lookup](expressions.md#named-geometry).

### OpenSCAD CSG Files

ShapeScript can import [CSG files](https://github.com/openscad/openscad/wiki/CSG-File-Format) exported from OpenSCAD:

```swift
import "Part.csg"
```

ShapeScript does not evaluate `.scad` source programs, so renaming a `.scad` file to `.csg` will not work in most cases. [Import options](#import-options) apply only to `.shape` files.

Both 2D and 3D geometry can be imported and are mapped to [paths](paths.md) and [meshes](meshes.md) respectively, and can then be used with ShapeScript's own geometry commands. For example, this code extrudes a 2D path defined in a CSG file:

```swift
extrude import "Profile.csg"
```

Not every feature of the CSG format is supported. ShapeScript may approximate or skip unsupported geometry features, and the resulting model may differ from the OpenSCAD original. Unknown or unsupported features will produce warnings or errors:

![Imported CSG file with warning](../../images/csg-import-warning.png)

**Note:** ShapeScript can also open CSG files directly in the viewer, or via the [command-line tool](cli.md). See [Getting Started](getting-started.md#opening-documents) for how to open a CSG document.

### SVG Files

SVG files can be imported as a path or group of paths, using element IDs as geometry names. Both open and closed paths are supported. Add a [fragment identifier](https://en.wikipedia.org/wiki/URI_fragment) to the filename to load just a specific element or group:

```swift
import "Drawing.svg"
fill import "Drawing.svg#outline"
extrude import "Drawing.svg#part"
```

The SVG importer supports paths, rectangles, circles, ellipses, polygons, polylines, lines, text, transforms and local `<use>` references. The imported scale is determined by the SVG document dimensions and `viewBox`. The SVG Y axis is flipped to point upwards for consistency with the ShapeScript coordinate system. Imported shapes retain their original positions.

SVG solid paint values use sRGB; importing them does not apply a gamma conversion. Opacity remains a linear coverage value. This is a geometry importer, not an SVG renderer: group opacity is distributed to child paths, so overlapping translucent shapes may differ from SVG group compositing. SVG filters and `color-interpolation` rendering modes are not reproduced.

Fill and stroke colors are preserved as path colors, but can be overridden with the ShapeScript `color` command. Gradients, patterns, images and masks and external references are not supported. Some text formatting features are also not currently supported. Convert these to paths in an SVG editor if precise results are required.

## Text and Data

In addition to scripts and 3D models, plain text files can be imported as a [string](literals.md#strings) value.

```swift
define text import "Text.txt"
```

Imported strings can then be displayed directly, or further processed using ShapeScript's [string functions](functions.md#strings):

```swift
for line in text.lines {
    print (trim line)
}
```

ShapeScript also supports importing JSON files as [structured data](literals.md#structured-data):

```swift
define data import "Data.json"
```

ShapeScript converts JSON arrays to tuples, and JSON objects to [objects](literals.md#objects). If the object uses the same member names as ShapeScript's [block syntax](blocks.md), it can be directly used to create meshes, polygons, points, materials, colors, vectors, and other structured values.

For example, the following JSON file describes a triangular mesh:

```json
{
    "name": "triangle",
    "polygons": [
        {
            "points": [
                { "position": [0, 0], "color": [1, 0, 0] },
                { "position": [1, 0], "color": [0, 1, 0] },
                { "position": [0, 1], "color": [0, 0, 1] }
            ]
        }
    ]
}
```

If this file is named `Triangle.json`, it can be imported and displayed like this:

```swift
define triangle import "Triangle.json"
mesh triangle
```

The top-level JSON object can be interpreted as a [mesh](meshes.md) because it matches the mesh object structure. Mesh objects support `name`, `polygons`, and `material` members. Polygon objects support `points` and `material`. Point objects support `position`, `x`, `y`, `z`, `color`, and `isCurved`. Materials use the same member names as [material block syntax](materials.md#material), such as `color`, `opacity`, `roughness`, `metallicity` and `glow`.

**Note:** ShapeScript currently only supports `txt` or `json` file extensions for data files. To import structured text in other formats you will need to change the file extension.

## Textures and Fonts

You can also import texture and font files. When you import a texture or font, the `import` expression returns a value that you can store, pass around, or reuse later:

```swift
define woodTexture import "Wood.png"
define uiFont import "UI.ttf"

texture woodTexture
font uiFont
```

This is different from passing a filename directly to the `texture` or `font` commands. Using a file path with those commands both loads the file _and_ immediately applies it to the current scope. Importing the file gives you a value without changing the current texture or font, which is useful when you want to store it in a symbol for later reuse.

## Dynamic Imports

It can sometimes be useful to generate the name of an imported file dynamically. For example if you have multiple numbered files to import, you might want to generate the names programatically.

You can do this using the [text interpolation](text.md#interpolation) feature. The following code, for example, will load the files "Shape1.shape", "Shape2.shape"... up to "Shape10.shape":

```swift
for n in 1 to 10 {
    import "Shape" n ".shape"
}
```

---
[Index](index.md) | Next: [Export](examples.md)
