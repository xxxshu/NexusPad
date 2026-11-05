from __future__ import annotations

import json
from pathlib import Path

import bpy


ASSET_DIR = Path(__file__).resolve().parents[1]
OUTPUT = ASSET_DIR.parents[2] / "app" / "assets" / "3d" / "nexuspad_joystick.glb"
PUBLIC_NODES = {
    "JoystickRoot",
    "JoystickBase",
    "JoystickSocket",
    "JoystickPivot",
    "PivotBall",
    "StickStem",
    "StickCap",
    "StemCapConnector",
    "CapBody",
    "CapTopInset",
}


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
    missing = sorted(PUBLIC_NODES - set(bpy.data.objects.keys()))
    if missing:
        raise RuntimeError(f"Missing public nodes: {missing}")
    if bpy.data.objects.get("GripGeometry") is not None:
        raise RuntimeError("GripGeometry must be removed from the runtime asset")
    image_nodes = [
        node.name
        for material in bpy.data.materials
        if material.use_nodes
        for node in material.node_tree.nodes
        if node.type == "TEX_IMAGE"
    ]
    if image_nodes:
        raise RuntimeError(f"Image dependencies are not allowed: {image_nodes}")
    if tuple(round(value, 7) for value in bpy.data.objects["JoystickPivot"].location) != (0.0, 0.0, 0.0):
        raise RuntimeError("JoystickPivot location must remain at the mechanical origin")

    bpy.ops.object.select_all(action="DESELECT")
    exported = descendants(root)
    for obj in exported:
        obj.select_set(True)
    bpy.context.view_layer.objects.active = root
    OUTPUT.parent.mkdir(parents=True, exist_ok=True)
    bpy.ops.export_scene.gltf(
        filepath=str(OUTPUT.resolve()),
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
    print("NEXUSPAD_EXPORT_RESULT=" + json.dumps({"output": str(OUTPUT.resolve()), "nodes": [obj.name for obj in exported]}))


if __name__ == "__main__":
    main()
