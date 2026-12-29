"""Bake the tree models into impostor atlases for distant forest trees.

    blender -b --python tools/bake_tree_impostors.py

Each tree is rendered orthographically from VIEWS directions around its trunk,
once with its flat material colours (albedo, alpha = coverage) and once with its
camera-space normals, so the game can light the impostors with the live sun.
Rows are models, columns are views. The game imports each atlas as a
Texture2DArray, one layer per cell, so mipmaps never bleed between cells.

Writes, under assets/vegetation/:
  tree_impostors_albedo.png, tree_impostors_normal.png
  tree_impostors.tres   models, views, and each model's frame in metres
"""

import math
import os
import sys
import tempfile

import bpy
import numpy as np

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MODELS = [
    "tree-oak_1", "tree-oak_2", "tree-oak_3",
    "tree-birch_1", "tree-birch_2", "tree-birch_3",
    "tree-poplar_1", "tree-poplar_2", "tree-poplar_3",
    "tree-pine_1", "tree-pine_2", "tree-pine_3",
]
VIEWS = 8
CELL = 256
# Empty border round the tree, as a share of its size, so the silhouette never
# touches the cell edge.
PAD = 0.03
OUT_DIR = os.path.join(ROOT, "assets", "vegetation")


def _albedo_material(src):
    mat = src.copy()
    mat.name = src.name + "_albedo"
    nt = mat.node_tree
    bsdf = next(n for n in nt.nodes if n.type == "BSDF_PRINCIPLED")
    colour = tuple(bsdf.inputs["Base Color"].default_value)
    nt.nodes.clear()
    out = nt.nodes.new("ShaderNodeOutputMaterial")
    emit = nt.nodes.new("ShaderNodeEmission")
    emit.inputs["Color"].default_value = colour
    nt.links.new(emit.outputs[0], out.inputs["Surface"])
    return mat


def _normal_material(src):
    mat = src.copy()
    mat.name = src.name + "_normal"
    nt = mat.node_tree
    nt.nodes.clear()
    out = nt.nodes.new("ShaderNodeOutputMaterial")
    geo = nt.nodes.new("ShaderNodeNewGeometry")
    xf = nt.nodes.new("ShaderNodeVectorTransform")
    xf.vector_type = "NORMAL"
    xf.convert_from = "WORLD"
    xf.convert_to = "CAMERA"
    # Blender's camera space looks down -Z; flip z so it points at the viewer,
    # matching the x-right, y-up, z-out frame the shader rebuilds.
    flip = nt.nodes.new("ShaderNodeVectorMath")
    flip.operation = "MULTIPLY"
    flip.inputs[1].default_value = (1.0, 1.0, -1.0)
    enc = nt.nodes.new("ShaderNodeVectorMath")
    enc.operation = "MULTIPLY_ADD"
    enc.inputs[1].default_value = (0.5, 0.5, 0.5)
    enc.inputs[2].default_value = (0.5, 0.5, 0.5)
    emit = nt.nodes.new("ShaderNodeEmission")
    nt.links.new(geo.outputs["Normal"], xf.inputs[0])
    nt.links.new(xf.outputs[0], flip.inputs[0])
    nt.links.new(flip.outputs[0], enc.inputs[0])
    nt.links.new(enc.outputs[0], emit.inputs["Color"])
    nt.links.new(emit.outputs[0], out.inputs["Surface"])
    return mat


def _bounds(obj):
    """Trunk-axis radius and height, in Blender metres (z up)."""
    mesh = obj.evaluated_get(bpy.context.evaluated_depsgraph_get()).to_mesh()
    pts = np.array([(obj.matrix_world @ v.co)[:] for v in mesh.vertices])
    return float(np.max(np.hypot(pts[:, 0], pts[:, 1]))), float(np.max(pts[:, 2]))


def _render(scene, path):
    scene.render.filepath = path
    bpy.ops.render.render(write_still=True)
    img = bpy.data.images.load(path)
    img.colorspace_settings.name = "Non-Color"
    px = np.array(img.pixels[:], dtype=np.float32).reshape(CELL, CELL, 4)
    bpy.data.images.remove(img)
    return px


def _bake_model(name, tmp):
    bpy.ops.wm.open_mainfile(filepath=os.path.join(ROOT, "scenes", "models", name + ".blend"))
    scene = bpy.context.scene
    for obj in list(scene.objects):
        if obj.type in {"LIGHT", "CAMERA"}:
            bpy.data.objects.remove(obj)
    trees = [o for o in scene.objects if o.type == "MESH"]
    radius, height = 0.0, 0.0
    for obj in trees:
        r, h = _bounds(obj)
        radius, height = max(radius, r), max(height, h)
    size = max(2.0 * radius, height)
    pad = PAD * size
    frame = size + 2.0 * pad

    r = scene.render
    r.engine = "BLENDER_EEVEE"
    r.resolution_x = r.resolution_y = CELL
    r.resolution_percentage = 100
    r.film_transparent = True
    r.dither_intensity = 0.0
    r.image_settings.file_format = "PNG"
    r.image_settings.color_mode = "RGBA"
    r.image_settings.color_depth = "8"
    scene.eevee.taa_render_samples = 32
    scene.display_settings.display_device = "sRGB"
    scene.view_settings.look = "None"
    scene.view_settings.exposure = 0.0
    scene.view_settings.gamma = 1.0

    cam_data = bpy.data.cameras.new("Impostor")
    cam_data.type = "ORTHO"
    cam_data.ortho_scale = frame
    cam_data.clip_start = 0.1
    cam_data.clip_end = 4.0 * frame + 10.0
    cam = bpy.data.objects.new("Impostor", cam_data)
    scene.collection.objects.link(cam)
    scene.camera = cam

    passes = {}
    for kind, make, view in (("albedo", _albedo_material, "Standard"),
                             ("normal", _normal_material, "Raw")):
        scene.view_settings.view_transform = view
        for obj in trees:
            for slot in obj.material_slots:
                base = slot.material.get("impostor_source", slot.material.name)
                src = bpy.data.materials[base]
                mat = make(src)
                mat["impostor_source"] = base
                slot.material = mat
        row = []
        dist = 2.0 * frame + 5.0
        for k in range(VIEWS):
            theta = 2.0 * math.pi * k / VIEWS
            cam.location = (dist * math.sin(theta), -dist * math.cos(theta), frame * 0.5 - pad)
            cam.rotation_euler = (math.pi * 0.5, 0.0, theta)
            row.append(_render(scene, os.path.join(tmp, "%s_%s_%d.png" % (name, kind, k))))
        passes[kind] = row
    return passes, frame, pad


def _dilate(rgba, steps=CELL // 4):
    """Spread the opaque colours into the transparent border, so filtering and
    mipmaps at the silhouette blend towards the tree's colour, not black."""
    rgb = rgba[..., :3].copy()
    known = rgba[..., 3] > 0.5
    for _ in range(steps):
        if known.all():
            break
        acc = np.zeros_like(rgb)
        cnt = np.zeros(known.shape, dtype=np.float32)
        for dy, dx in ((-1, 0), (1, 0), (0, -1), (0, 1)):
            k = np.roll(known, (dy, dx), axis=(0, 1))
            acc += np.roll(rgb, (dy, dx), axis=(0, 1)) * k[..., None]
            cnt += k
        grow = (~known) & (cnt > 0)
        rgb[grow] = acc[grow] / cnt[grow][:, None]
        known = known | grow
    out = rgba.copy()
    out[..., :3] = rgb
    return out


def _save(cells, path):
    rows = []
    for row in cells:
        rows.append(np.concatenate(row, axis=1))
    # Blender images are bottom-up; cells were rendered bottom-up too, so stack
    # the rows top model first by reversing.
    atlas = np.concatenate(rows[::-1], axis=0)
    h, w = atlas.shape[:2]
    img = bpy.data.images.new("atlas", w, h, alpha=True)
    img.colorspace_settings.name = "Non-Color"
    img.pixels[:] = atlas.ravel()
    img.filepath_raw = path
    img.file_format = "PNG"
    img.save()


def main():
    os.makedirs(OUT_DIR, exist_ok=True)
    albedo, normal, frames = [], [], []
    with tempfile.TemporaryDirectory() as tmp:
        for name in MODELS:
            passes, frame, pad = _bake_model(name, tmp)
            alpha = [c[..., 3:4] for c in passes["albedo"]]
            albedo.append([_dilate(c) for c in passes["albedo"]])
            # The normal pass's alpha is the same coverage; keep albedo's so
            # both layers agree on the silhouette.
            normal.append([_dilate(np.concatenate([c[..., :3], a], axis=-1))
                           for c, a in zip(passes["normal"], alpha)])
            frames.append((frame, pad))
            print("IMPOSTOR %s frame=%.3f m pad=%.3f m" % (name, frame, pad))
    _save(albedo, os.path.join(OUT_DIR, "tree_impostors_albedo.png"))
    _save(normal, os.path.join(OUT_DIR, "tree_impostors_normal.png"))
    with open(os.path.join(OUT_DIR, "tree_impostors.tres"), "w") as f:
        f.write('[gd_resource type="Resource" format=3]\n\n[resource]\n')
        f.write("metadata/views = %d\n" % VIEWS)
        f.write("metadata/models = PackedStringArray(%s)\n" % ", ".join(
            '"res://scenes/models/%s.blend"' % m for m in MODELS))
        f.write("metadata/frame = PackedFloat32Array(%s)\n" % ", ".join(
            "%.4f" % fr for fr, _ in frames))
        f.write("metadata/pad = PackedFloat32Array(%s)\n" % ", ".join(
            "%.4f" % p for _, p in frames))


main()
