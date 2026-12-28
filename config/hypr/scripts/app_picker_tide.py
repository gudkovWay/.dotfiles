"""Rift: shared geometry for the Wayland picker, pointer hits and PNG export."""

from __future__ import annotations

from contextlib import contextmanager
from dataclasses import dataclass
import math
import os
from pathlib import Path
from typing import Callable, Iterator

from PySide6.QtCore import QPointF, QRectF, Qt
from PySide6.QtGui import QColor, QFont, QFontMetricsF, QImage, QPainter, QPixmap

# Wayland and standalone PNG export both use EGL. Do not pass an OpenGL
# platform override down to applications launched by the picker.
_previous_platform = os.environ.get("PYOPENGL_PLATFORM")
os.environ["PYOPENGL_PLATFORM"] = "egl"
try:
    from OpenGL import GL as gl
    from OpenGL.GL.shaders import compileProgram, compileShader
finally:
    if _previous_platform is None:
        del os.environ["PYOPENGL_PLATFORM"]
    else:
        os.environ["PYOPENGL_PLATFORM"] = _previous_platform


VERTEX = """#version 330 core
void main() {
    gl_Position=vec4(gl_VertexID==1?3.:-1.,gl_VertexID==2?3.:-1.,0.,1.);
}
"""
RGBA = QImage.Format.Format_RGBA8888_Premultiplied
ICON_SIZE = 192
# One headline, four following results and an incoming row during a step.
ROWS = 6
SCOPE = QRectF(36, 360, 402, 44)


def data_dir() -> Path:
    return Path(os.environ.get("XDG_DATA_HOME") or Path.home() / ".local/share") / "noctalia-app-picker"


def layout(width: float, height: float) -> tuple[float, float, float]:
    """Anchor to the left edge, independent of the wallpaper's cover crop."""
    scale = min(height / 882, width / 688)
    return scale, 0., (height - scale * 882) / 2


def _ramp(lo: float, hi: float, v: float) -> float:
    x = min(1., max(0., (v - lo) / (hi - lo)))
    return x * x * (3 - 2 * x)


@dataclass(frozen=True, slots=True)
class Row:
    index: int
    distance: int
    x: float
    y: float
    position: float
    alpha: float

    def contains(self, point: QPointF) -> bool:
        if self.alpha < .45:
            return False
        headline = abs(self.position) < .5
        return (-35 <= point.x() - self.x <= (357 if headline else 253)
                and abs(point.y() - self.y) <= (43 if headline else 25))


@dataclass(frozen=True, slots=True)
class Motion:
    seconds: float
    opened: float
    closed: float
    offset: float
    kick: float

    @property
    def reveal(self) -> float:
        enter = 1 - (1 - min(1., max(0., self.opened))) ** 3.5
        return enter * (1 - _ramp(0., 1., self.closed))

    def scope_rect(self) -> QRectF:
        return SCOPE.translated(-74 * (1 - self.reveal), 0) if self.reveal > .78 else QRectF()

    def rows(self, count: int, selected: int) -> list[Row]:
        if not count:
            return []
        reveal = self.reveal
        offset = self.offset if count > 1 else 0.
        first = math.floor(offset)
        items = []
        for delta in range(first, first + min(count, ROWS)):
            d = delta - offset
            alpha = _ramp(-.72, -.08, d)
            # Recycle a short list's departing result below the last row only
            # after it has faded out above the headline. Never paint it twice.
            if count < ROWS and d < -.72:
                alpha = _ramp(-.72, -1., d)
                delta += count
                d += count
            if d >= 5:
                continue
            lag = max(d, 0.)
            enter = _ramp(.46 + .072 * lag, .90 + .02 * lag, reveal)
            x = 78 - 74 * (1 - reveal) - 16 * (1 - enter)
            y = 467 + 53 * d + 39 * _ramp(0., 1., d) + 22 * (1 - enter)
            alpha *= enter * _ramp(5., 4., d)
            items.append(Row((selected + delta) % count, delta, x, y, d, alpha))
        return sorted(items, key=lambda row: -abs(row.position))


@dataclass(frozen=True, slots=True)
class Caption:
    scope: str
    title: str
    query: str
    detail: str

    def paint(self) -> tuple[QImage, float]:
        # Only rerasterize text when the selection or search actually changes.
        # 2× raster, origin (40, 355). Keep header, title and search detail
        # in separate bands so the shader can reflect just the display type.
        image = QImage(840, 384, RGBA)
        image.fill(Qt.GlobalColor.transparent)
        with QPainter(image) as p:
            p.setPen(Qt.GlobalColor.white)
            header = QFont("Noto Sans")
            header.setBold(True)
            header.setPixelSize(24 if self.query else 28)
            header.setLetterSpacing(QFont.SpacingType.AbsoluteSpacing, 4 if self.query else 7)
            p.setFont(header)
            width = p.fontMetrics().horizontalAdvance(self.scope)
            p.drawText(786 - width if self.query else 46, 64, self.scope)
            header.setLetterSpacing(QFont.SpacingType.AbsoluteSpacing, 0)
            header.setBold(False)
            if self.query:
                header.setPixelSize(40)
                p.setFont(header)
                query = p.fontMetrics().elidedText(self.query, Qt.TextElideMode.ElideLeft, 684 - width)
                p.drawText(46, 68, query)
                p.fillRect(51 + p.fontMetrics().horizontalAdvance(query), 35, 3, 39, Qt.GlobalColor.white)
            if self.detail:
                header.setPixelSize(26)
                p.setFont(header)
                limit = 733 if self.query else 704 - width
                info = p.fontMetrics().elidedText(self.detail, Qt.TextElideMode.ElideRight, limit)
                x = 46 if self.query else 786 - p.fontMetrics().horizontalAdvance(info)
                p.drawText(x, 349 if self.query else 64, info)

            font = QFont("Noto Serif Display")
            font.setItalic(True)
            font.setWeight(QFont.Weight.Medium)
            font.setPixelSize(192)
            metrics = QFontMetricsF(font)
            bounds = metrics.tightBoundingRect(self.title)
            width = max(1., bounds.width(), metrics.horizontalAdvance(self.title))
            size = int(192 * min(1., 593 / width, 138 / max(1., bounds.height())))
            font.setPixelSize(max(58, size))
            p.setFont(font)
            metrics = QFontMetricsF(font)
            name = metrics.elidedText(self.title, Qt.TextElideMode.ElideRight, 593)
            bounds = metrics.tightBoundingRect(name)
            p.drawText(QPointF(184 - bounds.left(), 224 - bounds.center().y()), name)
        return image, max(1., bounds.width() / 2)


def _texture(unit: int, image: QImage) -> int:
    tex = int(gl.glGenTextures(1))
    gl.glActiveTexture(gl.GL_TEXTURE0 + unit)
    gl.glBindTexture(gl.GL_TEXTURE_2D, tex)
    gl.glTexParameteri(gl.GL_TEXTURE_2D, gl.GL_TEXTURE_MIN_FILTER, gl.GL_LINEAR_MIPMAP_LINEAR)
    gl.glTexParameteri(gl.GL_TEXTURE_2D, gl.GL_TEXTURE_MAG_FILTER, gl.GL_LINEAR)
    for axis in (gl.GL_TEXTURE_WRAP_S, gl.GL_TEXTURE_WRAP_T):
        gl.glTexParameteri(gl.GL_TEXTURE_2D, axis, gl.GL_CLAMP_TO_EDGE)
    gl.glTexImage2D(gl.GL_TEXTURE_2D, 0, gl.GL_RGBA8, image.width(), image.height(), 0,
                    gl.GL_RGBA, gl.GL_UNSIGNED_BYTE, image.constBits())
    gl.glGenerateMipmap(gl.GL_TEXTURE_2D)
    return tex


class Renderer:
    """One premultiplied pass over the left strip, never a desktop-sized photo."""

    def __init__(self) -> None:
        self.vao = int(gl.glGenVertexArrays(1))
        gl.glBindVertexArray(self.vao)
        fragment = Path(__file__).with_name('app_picker.frag').read_text(encoding='utf-8')
        self.program = compileProgram(compileShader(VERTEX, gl.GL_VERTEX_SHADER),
                                      compileShader(fragment, gl.GL_FRAGMENT_SHADER))
        gl.glUseProgram(self.program)
        self.uniform = {name: gl.glGetUniformLocation(self.program, name) for name in (
            'art', 'icons', 'labels', 'height', 'top', 'px', 'time', 'reveal',
            'kick', 'titleWidth', 'searching', 'portrait', 'darkBackdrop', 'count',
            'rows', 'entries')}
        for unit, name in enumerate(('art', 'icons', 'labels')):
            gl.glUniform1i(self.uniform[name], unit)
        art = QImage(str(data_dir() / 'tide.png'))
        self.has_art = not art.isNull()
        if not self.has_art:
            art = QImage(1, 1, RGBA)
            art.fill(QColor('#324058'))
        self.textures = [_texture(0, art.convertToFormat(RGBA)), 0, 0]
        self.caption: Caption | None = None
        self.rows: dict[str, int] = {}
        self.title_width = 1.

    def _replace(self, unit: int, image: QImage) -> None:
        if self.textures[unit]:
            gl.glDeleteTextures([self.textures[unit]])
        self.textures[unit] = _texture(unit, image)

    def draw(self, width: int, height: int, motion: Motion, rows: list[Row], caption: Caption,
             entries: dict[int, tuple[str, str]], pixmap: Callable[[int], QPixmap], running: set[int],
             *, desktop: bool, dark_backdrop: bool = False) -> None:
        gl.glViewport(0, 0, width, height)
        gl.glUseProgram(self.program)
        gl.glBindVertexArray(self.vao)
        if self.caption != caption:
            labels, self.title_width = caption.paint()
            self._replace(2, labels)
            self.caption = caption
        if not self.textures[1] or any(key not in self.rows for key, _ in entries.values()):
            # Pack each icon next to its 2× list label; reuse while scrolling.
            atlas = QImage(ICON_SIZE + 448, ROWS * ICON_SIZE, RGBA)
            atlas.fill(Qt.GlobalColor.transparent)
            self.rows.clear()
            with QPainter(atlas) as p:
                p.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform)
                font = QFont("Noto Sans")
                font.setPixelSize(48)
                p.setFont(font)
                p.setPen(Qt.GlobalColor.white)
                metrics = p.fontMetrics()
                for i, (key, name) in entries.items():
                    row = len(self.rows)
                    self.rows[key] = row
                    pm = pixmap(i)
                    y = row * ICON_SIZE
                    p.drawPixmap(QRectF(0, y, ICON_SIZE, ICON_SIZE), pm, QRectF(pm.rect()))
                    label = metrics.elidedText(name, Qt.TextElideMode.ElideRight, 428)
                    p.drawText(ICON_SIZE + 8, y + (ICON_SIZE + metrics.capHeight()) // 2, label)
            self._replace(1, atlas)
        for unit, texture in enumerate(self.textures):
            gl.glActiveTexture(gl.GL_TEXTURE0 + unit)
            gl.glBindTexture(gl.GL_TEXTURE_2D, texture)
        u = self.uniform
        scale, _, top = layout(width, height)
        gl.glUniform1f(u['height'], height)
        gl.glUniform1f(u['top'], top)
        gl.glUniform1f(u['px'], 1. / scale)
        gl.glUniform1f(u['time'], motion.seconds)
        gl.glUniform1f(u['reveal'], motion.reveal)
        gl.glUniform1f(u['kick'], motion.kick)
        gl.glUniform1f(u['titleWidth'], self.title_width)
        gl.glUniform1i(u['searching'], bool(caption.query))
        gl.glUniform1i(u['portrait'], self.has_art and not desktop)
        gl.glUniform1i(u['darkBackdrop'], dark_backdrop)
        gl.glUniform1i(u['count'], len(rows))
        for slot, row in enumerate(rows):
            gl.glUniform4f(u['rows'] + slot, row.x, row.y, row.position, row.alpha)
            gl.glUniform2f(u['entries'] + slot, self.rows[entries[row.index][0]], row.index in running)

        # The window still covers the monitor to receive outside clicks.
        gl.glClearColor(*((.129, .145, .169, 1.) if dark_backdrop else (0., 0., 0., 0.)))
        gl.glClear(gl.GL_COLOR_BUFFER_BIT)
        gl.glEnable(gl.GL_SCISSOR_TEST)
        gl.glScissor(0, 0, min(width, math.ceil(623 * scale)), height)
        gl.glDrawArrays(gl.GL_TRIANGLES, 0, 3)
        gl.glDisable(gl.GL_SCISSOR_TEST)


@contextmanager
def offscreen(width: int, height: int) -> Iterator[Renderer]:
    """PNG export must also work without DISPLAY or a Wayland socket."""
    from OpenGL import EGL as e

    display = e.eglGetPlatformDisplay(0x31DD, None, None)  # EGL_PLATFORM_SURFACELESS_MESA
    e.eglInitialize(display, None, None)
    try:
        e.eglBindAPI(e.EGL_OPENGL_API)
        attrs = (e.EGLint * 13)(e.EGL_SURFACE_TYPE, e.EGL_PBUFFER_BIT,
                                e.EGL_RENDERABLE_TYPE, e.EGL_OPENGL_BIT,
                                e.EGL_RED_SIZE, 8, e.EGL_GREEN_SIZE, 8, e.EGL_BLUE_SIZE, 8,
                                e.EGL_ALPHA_SIZE, 8, e.EGL_NONE)
        configs, count = (e.EGLConfig * 1)(), (e.EGLint * 1)()
        e.eglChooseConfig(display, attrs, configs, 1, count)
        if not count[0]:
            raise RuntimeError('No EGL RGBA pbuffer configuration')
        config = configs[0]
        size = (e.EGLint * 5)(e.EGL_WIDTH, width, e.EGL_HEIGHT, height, e.EGL_NONE)
        surface = e.eglCreatePbufferSurface(display, config, size)
        context = e.eglCreateContext(display, config, e.EGL_NO_CONTEXT, None)
        e.eglMakeCurrent(display, surface, surface, context)
        yield Renderer()
    finally:
        e.eglMakeCurrent(display, e.EGL_NO_SURFACE, e.EGL_NO_SURFACE, e.EGL_NO_CONTEXT)
        e.eglTerminate(display)


def read_frame(width: int, height: int) -> QImage:
    rgba = gl.glReadPixels(0, 0, width, height, gl.GL_RGBA, gl.GL_UNSIGNED_BYTE)
    return QImage(rgba, width, height, RGBA).flipped(Qt.Orientation.Vertical)
