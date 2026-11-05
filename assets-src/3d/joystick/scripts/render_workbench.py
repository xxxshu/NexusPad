from __future__ import annotations

from pathlib import Path

import bpy


ASSET_DIR = Path(__file__).resolve().parents[1]
OUTPUT = ASSET_DIR / "previews" / "joystick_workbench.png"


def main() -> None:
    scene = bpy.context.scene
    scene.render.engine = "BLENDER_WORKBENCH"
    scene.render.resolution_x = 900
    scene.render.resolution_y = 900
    scene.render.resolution_percentage = 100
    scene.render.image_settings.file_format = "PNG"
    scene.render.filepath = str(OUTPUT.resolve())
    scene.display.shading.light = "STUDIO"
    scene.display.shading.studio_light = "paint.sl"
    scene.display.shading.color_type = "MATERIAL"
    scene.display.shading.show_shadows = True
    scene.display.shading.show_cavity = True
    scene.display.shading.cavity_type = "BOTH"
    scene.display.shading.curvature_ridge_factor = 1.8
    scene.display.shading.curvature_valley_factor = 1.2
    scene.camera.data.lens = 62.0
    bpy.context.scene.render.film_transparent = False
    bpy.ops.render.render(write_still=True)
    print(f"WORKBENCH_PREVIEW={OUTPUT.resolve()}")


if __name__ == "__main__":
    main()
