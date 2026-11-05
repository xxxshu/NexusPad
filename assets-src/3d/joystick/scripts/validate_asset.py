from __future__ import annotations

import json
import math
import struct
from pathlib import Path

import bpy
import bmesh


ASSET_DIR = Path(__file__).resolve().parents[1]
GLB = ASSET_DIR.parents[2] / "app" / "assets" / "3d" / "nexuspad_joystick.glb"
REPORT = ASSET_DIR / "reports" / "asset-validation.json"
PUBLIC = ["JoystickRoot", "JoystickBase", "JoystickSocket", "JoystickPivot", "PivotBall", "StickStem", "StickCap", "StemCapConnector", "CapBody", "CapTopInset"]


def glb_json(path: Path) -> dict:
    data = path.read_bytes()
    magic, version, length = struct.unpack_from("<4sII", data, 0)
    if magic != b"glTF" or version != 2 or length != len(data):
        raise RuntimeError("Invalid GLB header")
    offset = 12
    json_chunk = None
    while offset < length:
        chunk_length, chunk_type = struct.unpack_from("<II", data, offset)
        chunk_data = data[offset + 8 : offset + 8 + chunk_length]
        if chunk_type == 0x4E4F534A:
            json_chunk = json.loads(chunk_data.decode("utf-8"))
            break
        offset += 8 + chunk_length
    if json_chunk is None:
        raise RuntimeError("GLB JSON chunk is missing")
    return json_chunk


def descendants(root: bpy.types.Object) -> list[bpy.types.Object]:
    result: list[bpy.types.Object] = []
    stack = [root]
    while stack:
        current = stack.pop()
        result.append(current)
        stack.extend(current.children)
    return result


def main() -> None:
    root = bpy.data.objects.get("JoystickRoot")
    if root is None:
        raise RuntimeError("JoystickRoot is missing")
    objects = descendants(root)
    names = {obj.name for obj in objects}
    missing = sorted(set(PUBLIC) - names)
    if missing:
        raise RuntimeError(f"Missing runtime nodes: {missing}")
    if bpy.data.objects.get("GripGeometry") is not None:
        raise RuntimeError("GripGeometry must be absent after the no-texture redesign")
    relationships = {
        "JoystickRoot": bpy.data.objects["JoystickRoot"].parent.name if bpy.data.objects["JoystickRoot"].parent else None,
        "JoystickBase": bpy.data.objects["JoystickBase"].parent.name,
        "JoystickSocket": bpy.data.objects["JoystickSocket"].parent.name,
        "JoystickPivot": bpy.data.objects["JoystickPivot"].parent.name,
        "PivotBall": bpy.data.objects["PivotBall"].parent.name,
        "StickStem": bpy.data.objects["StickStem"].parent.name,
        "StickCap": bpy.data.objects["StickCap"].parent.name,
        "StemCapConnector": bpy.data.objects["StemCapConnector"].parent.name,
        "CapBody": bpy.data.objects["CapBody"].parent.name,
        "CapTopInset": bpy.data.objects["CapTopInset"].parent.name,
    }
    expected_relationships = {
        "JoystickRoot": None,
        "JoystickBase": "JoystickRoot",
        "JoystickSocket": "JoystickBase",
        "JoystickPivot": "JoystickRoot",
        "PivotBall": "JoystickPivot",
        "StickStem": "JoystickPivot",
        "StickCap": "JoystickPivot",
        "StemCapConnector": "StickCap",
        "CapBody": "StickCap",
        "CapTopInset": "StickCap",
    }
    if relationships != expected_relationships:
        raise RuntimeError(f"Unexpected hierarchy: {relationships}")

    pivot = bpy.data.objects["JoystickPivot"]
    if any(abs(value) > 1e-6 for value in pivot.location) or any(abs(value) > 1e-6 for value in pivot.rotation_euler):
        raise RuntimeError("JoystickPivot must be at a clean, neutral local transform")
    if any(abs(value - 1.0) > 1e-6 for value in pivot.scale):
        raise RuntimeError("JoystickPivot scale must be one")

    image_nodes = [
        node.name
        for material in bpy.data.materials
        if material.use_nodes
        for node in material.node_tree.nodes
        if node.type == "TEX_IMAGE"
    ]
    mesh_stats = {}
    total_triangles = 0
    total_nonmanifold = 0
    total_zero_area = 0
    for obj in objects:
        if obj.type != "MESH":
            continue
        mesh = obj.data
        mesh.validate(clean_customdata=True)
        mesh.calc_loop_triangles()
        zero_area = sum(1 for poly in mesh.polygons if poly.area <= 1e-10)
        bm = bmesh.new()
        bm.from_mesh(mesh)
        nonmanifold = sum(1 for edge in bm.edges if not edge.is_manifold)
        bm.free()
        total_triangles += len(mesh.loop_triangles)
        total_zero_area += zero_area
        total_nonmanifold += nonmanifold
        mesh_stats[obj.name] = {
            "vertices": len(mesh.vertices),
            "polygons": len(mesh.polygons),
            "triangles": len(mesh.loop_triangles),
            "nonmanifold_edges": nonmanifold,
            "zero_area_faces": zero_area,
        }

    document = glb_json(GLB)
    glb_nodes = [node.get("name") for node in document.get("nodes", [])]
    glb_images = document.get("images", [])
    glb_textures = document.get("textures", [])
    glb_cameras = document.get("cameras", [])
    glb_animations = document.get("animations", [])
    checks = {
        "public_nodes_present": not missing,
        "hierarchy_matches_contract": relationships == expected_relationships,
        "pivot_neutral": True,
        "no_image_texture_nodes": not image_nodes,
        "glb_images_empty": not glb_images,
        "glb_textures_empty": not glb_textures,
        "glb_has_no_cameras": not glb_cameras,
        "glb_has_no_animations": not glb_animations,
        "glb_public_nodes_present": set(PUBLIC).issubset(set(glb_nodes)),
        "mesh_has_no_zero_area_faces": total_zero_area == 0,
        "grip_geometry_removed": bpy.data.objects.get("GripGeometry") is None,
    }
    report = {
        "status": "pass" if all(checks.values()) else "fail",
        "checks": checks,
        "blend": str((ASSET_DIR / "nexuspad_joystick.blend").resolve()),
        "glb": str(GLB.resolve()),
        "glb_bytes": GLB.stat().st_size,
        "glb_nodes": glb_nodes,
        "scene_runtime_nodes": [obj.name for obj in objects],
        "mesh_stats": mesh_stats,
        "triangle_count": total_triangles,
        "nonmanifold_edges": total_nonmanifold,
        "image_texture_nodes": image_nodes,
        "gltf_images": glb_images,
        "gltf_textures": glb_textures,
        "gltf_cameras": glb_cameras,
        "gltf_animations": glb_animations,
    }
    REPORT.parent.mkdir(parents=True, exist_ok=True)
    REPORT.write_text(json.dumps(report, indent=2), encoding="utf-8")
    print("ASSET_VALIDATION=" + json.dumps(report))
    if not all(checks.values()):
        raise RuntimeError("Asset validation failed")


if __name__ == "__main__":
    main()
