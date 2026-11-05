from __future__ import annotations

import json
import math
from pathlib import Path

import bpy
from mathutils import Vector


ASSET_DIR = Path(__file__).resolve().parents[1]
CHECKPOINT_DIR = ASSET_DIR / "checkpoints"
PREVIEW_DIR = ASSET_DIR / "previews"
REPORT_DIR = ASSET_DIR / "reports"
RUNTIME_GLB = ASSET_DIR.parents[2] / "app" / "assets" / "3d" / "nexuspad_joystick.glb"
MAIN_BLEND = ASSET_DIR / "nexuspad_joystick.blend"

CAP_RADIUS = 0.5
PIVOT_HEIGHT = 0.0


def ensure_directories() -> None:
    for path in (CHECKPOINT_DIR, PREVIEW_DIR, REPORT_DIR, RUNTIME_GLB.parent):
        path.mkdir(parents=True, exist_ok=True)


def reset_scene() -> None:
    bpy.ops.object.select_all(action="SELECT")
    bpy.ops.object.delete(use_global=False)
    for datablocks in (bpy.data.curves, bpy.data.meshes, bpy.data.materials, bpy.data.cameras, bpy.data.lights):
        for datablock in list(datablocks):
            if datablock.users == 0:
                datablocks.remove(datablock)


def make_collection(name: str) -> bpy.types.Collection:
    collection = bpy.data.collections.new(name)
    bpy.context.scene.collection.children.link(collection)
    return collection


def link_object(obj: bpy.types.Object, collection: bpy.types.Collection) -> None:
    for current in list(obj.users_collection):
        current.objects.unlink(obj)
    collection.objects.link(obj)


def make_empty(name: str, parent: bpy.types.Object | None, collection: bpy.types.Collection) -> bpy.types.Object:
    obj = bpy.data.objects.new(name, None)
    collection.objects.link(obj)
    obj.empty_display_type = "PLAIN_AXES"
    obj.empty_display_size = 0.12
    obj.parent = parent
    return obj


def make_material(name: str, color: tuple[float, float, float, float], metallic: float, roughness: float) -> bpy.types.Material:
    material = bpy.data.materials.new(name)
    material.use_nodes = True
    material.diffuse_color = color
    nodes = material.node_tree.nodes
    links = material.node_tree.links
    nodes.clear()
    output = nodes.new("ShaderNodeOutputMaterial")
    node = nodes.new("ShaderNodeBsdfPrincipled")
    node.name = "Principled BSDF"
    node.label = "Constant PBR"
    links.new(node.outputs["BSDF"], output.inputs["Surface"])
    node.inputs["Base Color"].default_value = color
    node.inputs["Metallic"].default_value = metallic
    node.inputs["Roughness"].default_value = roughness
    node.inputs["IOR"].default_value = 1.47
    return material


def make_lathe(name: str, profile: list[tuple[float, float]], segments: int, collection: bpy.types.Collection) -> bpy.types.Object:
    vertices: list[tuple[float, float, float]] = []
    faces: list[tuple[int, int, int, int]] = []
    rings: list[list[int]] = []
    for radius, z_value in profile:
        if radius <= 1e-8:
            center_index = len(vertices)
            vertices.append((0.0, 0.0, z_value))
            rings.append([center_index] * segments)
            continue
        ring: list[int] = []
        for segment in range(segments):
            theta = math.tau * segment / segments
            ring.append(len(vertices))
            vertices.append((radius * math.cos(theta), radius * math.sin(theta), z_value))
        rings.append(ring)

    def add_strip(lower: list[int], upper: list[int]) -> None:
        lower_center = len(set(lower)) == 1
        upper_center = len(set(upper)) == 1
        for segment in range(segments):
            nxt = (segment + 1) % segments
            if lower_center and upper_center:
                continue
            if lower_center:
                faces.append((lower[segment], upper[segment], upper[nxt]))
            elif upper_center:
                faces.append((lower[segment], lower[nxt], upper[segment]))
            else:
                faces.append((lower[segment], lower[nxt], upper[nxt], upper[segment]))

    for row in range(len(rings) - 1):
        add_strip(rings[row], rings[row + 1])
    if profile[0][0] > 1e-8 and profile[-1][0] > 1e-8:
        add_strip(rings[-1], rings[0])

    mesh = bpy.data.meshes.new(f"{name}Mesh")
    mesh.from_pydata(vertices, [], faces)
    mesh.update()
    obj = bpy.data.objects.new(name, mesh)
    collection.objects.link(obj)
    for index, polygon in enumerate(mesh.polygons):
        polygon.use_smooth = index >= segments
    return obj


def make_shell_lathe(name: str, profile: list[tuple[float, float]], segments: int, collection: bpy.types.Collection) -> bpy.types.Object:
    vertices: list[tuple[float, float, float]] = []
    faces: list[tuple[int, int, int, int]] = []
    rings: list[list[int]] = []
    for radius, z_value in profile:
        ring: list[int] = []
        for segment in range(segments):
            theta = math.tau * segment / segments
            ring.append(len(vertices))
            vertices.append((radius * math.cos(theta), radius * math.sin(theta), z_value))
        rings.append(ring)
    for row in range(len(rings)):
        next_row = (row + 1) % len(rings)
        for segment in range(segments):
            next_segment = (segment + 1) % segments
            faces.append((rings[row][segment], rings[row][next_segment], rings[next_row][next_segment], rings[next_row][segment]))
    mesh = bpy.data.meshes.new(f"{name}Mesh")
    mesh.from_pydata(vertices, [], faces)
    mesh.update()
    obj = bpy.data.objects.new(name, mesh)
    collection.objects.link(obj)
    for polygon in mesh.polygons:
        polygon.use_smooth = True
    return obj


def make_torus(name: str, major_radius: float, minor_radius: float, z_value: float, collection: bpy.types.Collection, major_segments: int = 96, minor_segments: int = 16) -> bpy.types.Object:
    vertices: list[tuple[float, float, float]] = []
    faces: list[tuple[int, int, int, int]] = []
    for major_index in range(major_segments):
        major_theta = math.tau * major_index / major_segments
        for minor_index in range(minor_segments):
            minor_theta = math.tau * minor_index / minor_segments
            radius = major_radius + minor_radius * math.cos(minor_theta)
            vertices.append((radius * math.cos(major_theta), radius * math.sin(major_theta), z_value + minor_radius * math.sin(minor_theta)))
    for major_index in range(major_segments):
        next_major = (major_index + 1) % major_segments
        for minor_index in range(minor_segments):
            next_minor = (minor_index + 1) % minor_segments
            a = major_index * minor_segments + minor_index
            b = next_major * minor_segments + minor_index
            c = next_major * minor_segments + next_minor
            d = major_index * minor_segments + next_minor
            faces.append((a, b, c, d))
    mesh = bpy.data.meshes.new(f"{name}Mesh")
    mesh.from_pydata(vertices, [], faces)
    mesh.update()
    obj = bpy.data.objects.new(name, mesh)
    collection.objects.link(obj)
    for polygon in mesh.polygons:
        polygon.use_smooth = True
    return obj


def make_inset(name: str, collection: bpy.types.Collection, segments: int = 112, rings: int = 24) -> bpy.types.Object:
    vertices: list[tuple[float, float, float]] = [(0.0, 0.0, 1.161)]
    faces: list[tuple[int, ...]] = []
    radius_max = 0.326
    for ring in range(1, rings + 1):
        radius = radius_max * ring / rings
        for segment in range(segments):
            theta = math.tau * segment / segments
            bowl = 0.031 * (radius / radius_max) ** 1.75
            noise = 0.0
            vertices.append((radius * math.cos(theta), radius * math.sin(theta), 1.161 + bowl + noise))
    for segment in range(segments):
        faces.append((0, 1 + segment, 1 + (segment + 1) % segments))
    for ring in range(1, rings):
        inner = 1 + (ring - 1) * segments
        outer = 1 + ring * segments
        for segment in range(segments):
            nxt = (segment + 1) % segments
            faces.append((inner + segment, outer + segment, outer + nxt, inner + nxt))
    top_outer_start = 1 + (rings - 1) * segments
    bottom_ring_start = len(vertices)
    bottom_z = 1.139
    for segment in range(segments):
        theta = math.tau * segment / segments
        vertices.append((radius_max * math.cos(theta), radius_max * math.sin(theta), bottom_z))
    bottom_center = len(vertices)
    vertices.append((0.0, 0.0, bottom_z))
    for segment in range(segments):
        nxt = (segment + 1) % segments
        faces.append((top_outer_start + segment, bottom_ring_start + segment, bottom_ring_start + nxt, top_outer_start + nxt))
        faces.append((bottom_center, bottom_ring_start + nxt, bottom_ring_start + segment))
    mesh = bpy.data.meshes.new(f"{name}Mesh")
    mesh.from_pydata(vertices, [], faces)
    mesh.update()
    obj = bpy.data.objects.new(name, mesh)
    collection.objects.link(obj)
    for polygon in mesh.polygons:
        polygon.use_smooth = True
    bevel = obj.modifiers.new("InsetEdgeSoftening", "BEVEL")
    bevel.width = 0.004
    bevel.segments = 2
    return obj


def apply_modifiers(obj: bpy.types.Object) -> None:
    bpy.context.view_layer.objects.active = obj
    obj.select_set(True)
    for modifier in list(obj.modifiers):
        bpy.ops.object.modifier_apply(modifier=modifier.name)
    obj.select_set(False)


def configure_scene() -> None:
    scene = bpy.context.scene
    scene.unit_settings.system = "NONE"
    scene.render.engine = "BLENDER_EEVEE"
    scene.render.resolution_x = 900
    scene.render.resolution_y = 900
    scene.render.resolution_percentage = 100
    scene.render.image_settings.file_format = "PNG"
    scene.render.film_transparent = False
    scene.render.image_settings.color_mode = "RGBA"
    scene.render.image_settings.color_depth = "8"
    scene.render.resolution_percentage = 100
    scene.view_settings.look = "AgX - Medium High Contrast"
    scene.world.color = (0.035, 0.045, 0.06)
    scene.render.filepath = str(PREVIEW_DIR / "preview.png")


def add_preview_environment(collection: bpy.types.Collection) -> tuple[bpy.types.Object, bpy.types.Object]:
    bpy.ops.mesh.primitive_plane_add(size=200.0, location=(0.0, 0.0, -0.015))
    ground = bpy.context.object
    ground.name = "PreviewGround"
    link_object(ground, collection)
    ground_material = make_material("PreviewGroundMaterial", (0.055, 0.07, 0.09, 1.0), 0.0, 0.5)
    ground.data.materials.append(ground_material)

    camera_data = bpy.data.cameras.new("PreviewCameraData")
    camera = bpy.data.objects.new("PreviewCamera", camera_data)
    collection.objects.link(camera)
    camera.data.lens = 58.0
    camera.data.sensor_width = 36.0
    bpy.context.scene.camera = camera

    light_specs = (
        ("KeyLight", "AREA", (2.7, -3.0, 4.3), 720.0, 3.2, (1.0, 0.82, 0.68)),
        ("FillLight", "AREA", (-3.4, -1.1, 2.7), 520.0, 3.8, (0.55, 0.72, 1.0)),
        ("RimLight", "AREA", (1.0, 3.5, 3.8), 850.0, 2.6, (0.65, 0.8, 1.0)),
    )
    for name, light_type, location, energy, size, color in light_specs:
        light_data = bpy.data.lights.new(name=f"{name}Data", type=light_type)
        light_data.energy = energy
        light_data.shape = "DISK"
        light_data.size = size
        light_data.color = color
        light = bpy.data.objects.new(name, light_data)
        light.location = location
        collection.objects.link(light)
        point_camera(light, Vector((0.0, 0.0, 0.85)))
    return ground, camera


def point_camera(obj: bpy.types.Object, target: Vector) -> None:
    obj.rotation_euler = (target - obj.location).to_track_quat("-Z", "Y").to_euler()


def render_preview(camera: bpy.types.Object, filename: str, location: tuple[float, float, float], target: tuple[float, float, float], lens: float = 58.0) -> Path:
    camera.location = location
    camera.data.lens = lens
    point_camera(camera, Vector(target))
    output = (PREVIEW_DIR / filename).resolve()
    bpy.context.scene.render.filepath = str(output)
    bpy.ops.render.render(write_still=True)
    return output


def runtime_objects(root: bpy.types.Object) -> list[bpy.types.Object]:
    result: list[bpy.types.Object] = []
    stack = [root]
    while stack:
        current = stack.pop()
        result.append(current)
        stack.extend(current.children)
    return result


def mesh_stats(objects: list[bpy.types.Object]) -> dict[str, object]:
    mesh_objects = [obj for obj in objects if obj.type == "MESH"]
    depsgraph = bpy.context.evaluated_depsgraph_get()
    triangles = 0
    vertices = 0
    bounds: list[Vector] = []
    for obj in mesh_objects:
        evaluated = obj.evaluated_get(depsgraph)
        mesh = evaluated.to_mesh()
        mesh.calc_loop_triangles()
        triangles += len(mesh.loop_triangles)
        vertices += len(mesh.vertices)
        bounds.extend(obj.matrix_world @ Vector(corner) for corner in obj.bound_box)
        evaluated.to_mesh_clear()
    minimum = [min(point[index] for point in bounds) for index in range(3)]
    maximum = [max(point[index] for point in bounds) for index in range(3)]
    return {
        "node_count": len(objects),
        "mesh_node_count": len(mesh_objects),
        "material_count": len({material.name for obj in mesh_objects for material in obj.data.materials if material}),
        "vertex_count": vertices,
        "triangle_count": triangles,
        "bounding_box": {"min": minimum, "max": maximum},
        "cap_max_diameter": CAP_RADIUS * 2.0,
        "pivot": [0.0, 0.0, PIVOT_HEIGHT],
        "external_image_nodes": sum(
            1
            for material in bpy.data.materials
            if material.use_nodes
            for node in material.node_tree.nodes
            if node.type == "TEX_IMAGE"
        ),
    }


def export_runtime(root: bpy.types.Object) -> None:
    bpy.ops.object.select_all(action="DESELECT")
    for obj in runtime_objects(root):
        obj.select_set(True)
    bpy.context.view_layer.objects.active = root
    bpy.ops.export_scene.gltf(
        filepath=str(RUNTIME_GLB.resolve()),
        export_format="GLB",
        use_selection=True,
        export_yup=True,
        export_materials="EXPORT",
        export_cameras=False,
        export_lights=False,
        export_animations=False,
        export_skins=False,
        export_morph=False,
        export_extras=True,
    )


def write_build_report(stats: dict[str, object], previews: list[Path]) -> None:
    report = {
        "generator": "Blender bpy deterministic build",
        "blender_version": bpy.app.version_string,
        "coordinate_contract": "+Z up; cap diameter normalized to 1.0; JoystickPivot at mechanical pivot; PivotBall seated in JoystickBase",
        "materials": {
            "JoystickRubber": {"base_color_srgb": [0.010, 0.014, 0.022, 1.0], "metallic": 0.0, "roughness": 0.62, "ior": 1.47},
            "JoystickStem": {"base_color_srgb": [0.004, 0.006, 0.010, 1.0], "metallic": 0.0, "roughness": 0.4, "ior": 1.47},
            "JoystickBase": {"base_color_srgb": [0.015, 0.020, 0.032, 1.0], "metallic": 0.0, "roughness": 0.48, "ior": 1.47},
        },
        "stats": stats,
        "glb_bytes": RUNTIME_GLB.stat().st_size if RUNTIME_GLB.exists() else 0,
        "previews": [str(path) for path in previews],
        "source_blend": str(MAIN_BLEND.resolve()),
        "runtime_glb": str(RUNTIME_GLB.resolve()),
    }
    (REPORT_DIR / "asset-stats.json").write_text(json.dumps(report, indent=2), encoding="utf-8")


def main() -> None:
    ensure_directories()
    reset_scene()
    configure_scene()
    runtime_collection = make_collection("JoystickRuntime")
    preview_collection = make_collection("PreviewOnly")

    rubber = make_material("JoystickRubber", (0.010, 0.014, 0.022, 1.0), 0.0, 0.62)
    stem_material = make_material("JoystickStem", (0.004, 0.006, 0.010, 1.0), 0.0, 0.4)
    base_material = make_material("JoystickBase", (0.015, 0.020, 0.032, 1.0), 0.0, 0.48)

    root = make_empty("JoystickRoot", None, runtime_collection)
    pivot = make_empty("JoystickPivot", root, runtime_collection)
    base = make_shell_lathe(
        "JoystickBase",
        [(0.50, -0.34), (0.49, -0.26), (0.44, -0.10), (0.37, 0.035), (0.33, 0.10), (0.29, 0.10), (0.275, 0.035), (0.32, -0.10), (0.40, -0.25), (0.45, -0.34)],
        128,
        runtime_collection,
    )
    base.parent = root
    base.data.materials.append(base_material)
    socket = make_torus("JoystickSocket", 0.30, 0.032, 0.105, runtime_collection)
    socket.parent = base
    socket.data.materials.append(stem_material)

    pivot_ball = make_lathe(
        "PivotBall",
        [(0.0, -0.24), (0.09, -0.22), (0.16, -0.16), (0.21, -0.06), (0.235, 0.05), (0.22, 0.14), (0.17, 0.20), (0.09, 0.235), (0.0, 0.245)],
        96,
        runtime_collection,
    )
    pivot_ball.parent = pivot
    pivot_ball.data.materials.append(stem_material)

    stem = make_lathe(
        "StickStem",
        [(0.0, 0.15), (0.10, 0.15), (0.13, 0.19), (0.145, 0.26), (0.16, 0.62), (0.175, 0.76), (0.20, 0.84), (0.0, 0.94)],
        96,
        runtime_collection,
    )
    stem.parent = pivot
    stem.data.materials.append(stem_material)

    cap = make_empty("StickCap", pivot, runtime_collection)
    connector = make_lathe(
        "StemCapConnector",
        [(0.0, 0.82), (0.16, 0.82), (0.20, 0.85), (0.235, 0.89), (0.295, 0.92), (0.31, 0.95), (0.0, 0.95)],
        96,
        runtime_collection,
    )
    connector.parent = cap
    connector.data.materials.append(stem_material)
    cap_body = make_lathe(
        "CapBody",
        [(0.318, 1.142), (0.326, 1.192), (0.37, 1.222), (0.43, 1.242), (0.48, 1.205), (0.5, 1.14), (0.493, 1.055), (0.472, 0.96), (0.438, 0.915), (0.382, 0.90), (0.318, 0.91)],
        128,
        runtime_collection,
    )
    cap_body.parent = cap
    cap_body.data.materials.append(rubber)
    body_bevel = cap_body.modifiers.new("CapEdgeSoftening", "BEVEL")
    body_bevel.width = 0.006
    body_bevel.segments = 2

    inset = make_inset("CapTopInset", runtime_collection)
    inset.parent = cap
    inset.data.materials.append(rubber)

    apply_modifiers(stem)
    apply_modifiers(cap_body)
    apply_modifiers(inset)
    bpy.ops.wm.save_as_mainfile(filepath=str((CHECKPOINT_DIR / "nexuspad_joystick_B1_profile.blend").resolve()))
    bpy.ops.wm.save_as_mainfile(filepath=str((CHECKPOINT_DIR / "nexuspad_joystick_B2_mechanical_socket.blend").resolve()))

    _, camera = add_preview_environment(preview_collection)
    bpy.ops.wm.save_as_mainfile(filepath=str(MAIN_BLEND.resolve()))

    previews = [
        render_preview(camera, "joystick_top.png", (0.0, 0.0, 4.2), (0.0, 0.0, 0.92), 64.0),
        render_preview(camera, "joystick_side.png", (0.0, -3.7, 1.28), (0.0, 0.0, 0.72), 62.0),
        render_preview(camera, "joystick_three_quarter.png", (2.65, -3.0, 2.35), (0.0, 0.0, 0.78), 62.0),
    ]

    pivot.rotation_euler = (math.radians(13.0), math.radians(-13.0), 0.0)
    previews.append(render_preview(camera, "joystick_tilted.png", (2.65, -3.0, 2.35), (0.0, 0.0, 0.78), 62.0))
    pivot.rotation_euler = (0.0, 0.0, 0.0)

    export_runtime(root)
    stats = mesh_stats(runtime_objects(root))
    stats["removed_grip_geometry"] = True
    stats["mechanical_parts"] = ["JoystickBase", "JoystickSocket", "PivotBall", "StickStem", "StemCapConnector", "CapBody", "CapTopInset"]
    write_build_report(stats, previews)
    bpy.ops.wm.save_as_mainfile(filepath=str(MAIN_BLEND.resolve()))
    print("NEXUSPAD_BUILD_RESULT=" + json.dumps({
        "blend": str(MAIN_BLEND.resolve()),
        "glb": str(RUNTIME_GLB.resolve()),
        "stats": stats,
        "previews": [str(path) for path in previews],
    }))


if __name__ == "__main__":
    main()
