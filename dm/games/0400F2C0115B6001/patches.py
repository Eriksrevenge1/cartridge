# The Legend of Zelda: Tears of the Kingdom – Nintendo Switch 2 Edition (0400F2C0115B6001): the rewriter's patches of this game's own builds. dm/tools/patch_nso.py loads every
# profile's patches.py and applies those of a module's NSO build ID; FRAME_STEP as described there ("Registered patches"). The frame step here only carries native 21:9: the game
# keeps its own frame pacing (SCREEN_ASPECT_WIDE_ONLY), as Super Mario Odyssey's does.
#
# The same hooks as the Switch 1 version's native 21:9 (../0100F2C0115B6000/patches.py screen_wide), found again in the Switch 2 main (1.4.3, 6fc84352…): the code around each site is
# the Switch 1 code built again, with the same instruction at the site except the swapchain (3840x2160 here, 1920x1080 there) and the scene's render-height factor (the store of the
# factor here, its integer height there). Widths come from the heights and the host's 1080-line width (+0xa0, zero: off): h * base / 1080, 5040x2160 at 21:9, 5120x2160 at 64:27;
# the canvas scale is +0xb4 (21/16 or 4/3) and the aspect +0x58 (21/9 or 64/27).
import os
import struct
from importlib.util import module_from_spec, spec_from_file_location

from engine_patches import totk_screen_pick_finalization, totk_screen_pick_finalization_binding
from nso_asm import ADDI, ADRP

_spec = spec_from_file_location('totk_switch1_patches', os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '0100F2C0115B6000', 'patches.py'))
_s1 = module_from_spec(_spec); _spec.loader.exec_module(_s1)
_wide_stub, _wide_pane = _s1._wide_stub, _s1._wide_pane


def _width_from_height(h_reg):
    """w17 = h * (the host's 1080-line width, w17 at entry) / 1080, even; w9 is the scratch register."""
    return (0x1b117c11 | (h_reg << 5),           # mul w17,wH,w17
            0x52808709,                          # mov w9,#1080
            0x1ac90a31,                          # udiv w17,w17,w9
            0x121f7a31)                          # and w17,w17,#~1


def screen_wide(ctx):
    """Native 21:9 for the Switch 2 1.4.3 main."""
    if not ctx.state:
        return
    # The framework's swapchain {3840,2160} (nnMain's target, main+0xc0b22c: mov x8,#3840 before the movk of 2160 and the store of both): 5040 wide, the height kept.
    _wide_stub(ctx, 0xc0b22c, (0xd281e008,), lambda _: (0x531f7a28,),   # lsl w8,w17,#1: twice the host's 1080-line width (5040 at 21:9, 5120 at 64:27)
               '21:9 native swapchain width', original_first=True)

    # The display canvas and its presentation crop (x3 = {width, height}, x19 the display): the width follows the height, published to display slot 0 and, by the original
    # store, to the crop. x4 is the height the original sets; x9 is overwritten before it is read (the call after it).
    def canvas(_):
        return (0xd360fc64,                      # lsr x4,x3,#32
                *_width_from_height(4),
                0xb3407e23,                      # bfi x3,x17,#0,#32
                0xf9000a63)                      # str x3,[x19,#0x10]
    _wide_stub(ctx, 0x60f344, (0xd360fc64, 0xf9028663), canvas, '21:9 display canvas and presentation crop')

    # The scene's render-size factors: one factor (the display's width over its nominal width) is stored for both axes (+0x3c30 width, +0x3c34 height), which the view's
    # render size (main+0x8682b4) multiplies by. The wider canvas raises it by 21/16; the height's factor is divided back, before dynamic resolution and DM_RENDER_SCALE.
    # s0 is loaded again each pass of the loop; s17 is saved around the division.
    def scene_height(_):
        return (0x3c9f0ff1,                      # str q17,[sp,#-16]!
                0xbd40b611,                      # ldr s17,[x16,#0xb4] (21/16)
                0x1e311811,                      # fdiv s17,s0,s17
                0xbd3c3571,                      # str s17,[x11,#0x3c34]
                0x3cc107f1)                      # ldr q17,[sp],#16
    _wide_stub(ctx, 0x6b6ed4, (0xbd3c3560,), scene_height, '21:9 keeps the scene render height', original_first=True)

    # The scene projections (sead::PerspectiveProjection aspect, +0xb0): two loads of a stored aspect and the two viewport divisions, each just before its store. A 16:9 aspect
    # becomes 21:9; any other is left alone. The vertical angle is unchanged.
    for site, word in ((0x6e0748, 0xbd414260), (0xc3d56c, 0xbd406ac0), (0x2085338, 0x1e211800), (0x25fd2ac, 0x1e211800)):
        def perspective(start):
            return (0x5291c731,                  # mov w17,#0x8e39
                    0x72a7fc71,                  # movk w17,#0x3fe3,lsl #16; 16/9
                    0x1e260010,                  # fmov w16,s0
                    0x4a100231,                  # eor w17,w17,w16
                    _s1.CBNZW(17, start + 16, start + 28),   # leave other aspects alone
                    ADRP(16, start + 20, ctx.state),
                    0xbd405a00)                  # ldr s0,[x16,#0x58] (21/9)
        _wide_stub(ctx, site, (word,), perspective, '21:9 scene perspective; vertical FOV unchanged', original_first=True)

    # The named heap sizes (KiB, made bytes here): the dynamic render-target heap and its Graphics parent grow by 512 MiB: four times the Switch 1's 112 MiB for its 1080-line
    # 21:9 targets (these are 2160-line), with room for 64:27. x9 and x10 are dead: the function returns after the store.
    dynamic_name = ctx.address(0xd5aae4)     # "DynamicTextureAllocatorMem", the one reference
    graphics_name = ctx.address(0x2c20c68)   # a "Graphics" (only its bytes are compared)
    def heap(start):
        return (0xf9400289,                      # ldr x9,[x20], the requested name
                ADRP(17, start + 4, dynamic_name),
                ADDI(17, 17, dynamic_name & 0xfff),
                0xeb11013f,                      # cmp x9,x17
                0x54000120,                      # b.eq grow
                ADRP(17, start + 20, graphics_name),
                ADDI(17, 17, graphics_name & 0xfff),
                0xf940012a,                      # ldr x10,[x9] (first eight name bytes)
                0xf9400231,                      # ldr x17,[x17] ("Graphics")
                0xeb11015f,                      # cmp x10,x17
                0x54000081,                      # b.ne done
                0x3940212a,                      # ldrb w10,[x9,#8]
                0x3500004a,                      # cbnz w10,done
                ADDI(8, 8, 128, 1))              # add x8,x8,#128,lsl #12 (512 MiB in KiB)
    _wide_stub(ctx, 0x99c8d8, (0xd376d508,), heap, '21:9 transient render-target and parent heap budgets')

    # nn::ui2d's pane matrix (x0 the pane, x9 its parent, s4 its X scale, s0 its X translation): authored UI keeps its 16:9 geometry; full-screen fades and backdrops fill the screen
    _wide_stub(ctx, 0x1124620, (0x2d471402,), _wide_pane, '21:9 Ui2d keeps centred UI geometry and covers the screen with backdrop panes')
    ctx.capabilities.update(('SCREEN_ASPECT_WIDE', 'SCREEN_ASPECT_WIDE_ONLY', 'SCREEN_ASPECT_WIDE64'))


FRAME_STEP = {'6fc84352f8ff29908d3e708f11be183a': screen_wide}
# The ScreenPicker lifetime fix is structural and shared with the Switch 1 version (matched by code, not build ID).
MATCH_STUBS = {'main': [totk_screen_pick_finalization]}

_BINDING_WIDE = [
    {'what': 'native 21:9 output, 3D view and UI', 'now': 'build', 'goal': 'game', 'purpose': 'rendering',
     'why': 'the Switch 1 hooks found again in the Switch 2 main: the swapchain (4K here), canvas, scene height factor, four perspective sites, named heaps and Ui2d pane matrix must match together.',
     'blocked': 'one build checked; the Switch 1 version is a different executable with its own hooks.',
     'checked': 'Switch 2 1.4.3 main at every hook (each site unique in its pattern); ARM64 tests run the width, canvas, scene height and pane code.'},
]
BINDING = _BINDING_WIDE + totk_screen_pick_finalization_binding
