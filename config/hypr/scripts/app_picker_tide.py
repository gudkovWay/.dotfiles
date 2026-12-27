"""Tide: the same lens geometry drives Wayland painting, pointer hits and PNG export."""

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
# Seven resting places and one incoming icon while crossing the boundary.
ROWS = 8
SCOPE = QRectF(250, 384, 338, 37)
TITLE = QRectF(250, 421, 338, 78)


def data_dir() -> Path:
    return Path(os.environ.get("XDG_DATA_HOME") or Path.home() / ".local/share") / "noctalia-app-picker"


def layout(width: float, height: float) -> tuple[float, float, float]:
    """Fit the whole arc, even on an ultrawide where the photo is cropped vertically."""
    scale = min(height / 882, width / 688)
    x = max(0.0, (width / 1568 - scale) * 134)
    return scale, x, (height - scale * 882) / 2


def _ramp(lo: float, hi: float, v: float) -> float:
    x = min(1., max(0., (v - lo) / (hi - lo)))
    return x * x * (3 - 2 * x)


@dataclass(frozen=True, slots=True)
class Lens:
    index: int
    distance: int
    x: float
    y: float
    radius: float
    focus: float
    alpha: float
    tension: float

    def contains(self, point: QPointF) -> bool:
        return self.alpha > .25 and math.hypot(point.x() - self.x, point.y() - self.y) <= self.radius


@dataclass(frozen=True, slots=True)
class Motion:
    seconds: float
    opened: float
    closed: float
    offset: float
    kick: float

    def lenses(self, count: int, selected: int) -> list[Lens]:
        if count == 0:
            return []
        phase = self.seconds * math.tau / 8
        # Only one copy of each result. A short list wraps on its far side,
        # never by teleporting the outgoing selection to the other side.
        first = math.floor(self.offset - min(count, ROWS) / 2) + 1
        items = []
        for delta in range(first, first + min(count, ROWS)):
            u = delta - self.offset
            d = abs(u)
            if d >= 3.64:
                continue
            index = (selected + delta) % count
            focus = math.exp(-((d / .668) ** 2))
            delay = .052 * d
            enter = 1 - (1 - min(1., max(0., (self.opened - delay) / .49))) ** 3.8
            collapse = _ramp(.14 - delay, .56 - delay, self.closed)
            spread = enter * (1 - collapse)
            angle = u * (.357 + .284 / (1 + .594 * d) + .078 * math.exp(-.5 * u * u)) * spread
            drift = 1.7 + 1.48 * d
            x = 134 + 349 * (1 - math.cos(angle)) + math.cos(2 * phase + index * 2.7) * drift - 13 * (1 - enter)
            y = 452 + 287 * math.sin(angle) + math.sin(3 * phase + index * 1.3) * drift - 4 * (1 - enter)
            wobble = math.exp(-(((self.opened - delay - .347) / .082) ** 2))
            radius = (27 + 21.5 * math.exp(-.51 * (d - 1)) + 27.5 * focus)
            radius *= (.19 + .81 * spread + .073 * wobble) * (1 - .043 * self.kick)
            alpha = _ramp(delay, delay + .173, self.opened) * _ramp(.96, .54, collapse)
            alpha *= _ramp(3.64, 3.05, d) * (1 - .15 * _ramp(.65, 3.2, d))
            items.append(Lens(index, delta, x, y, radius, focus, alpha, self.kick + .68 * wobble + .74 * collapse))
        return sorted(items, key=lambda item: item.focus)


@dataclass(frozen=True, slots=True)
class Caption:
    scope: str
    title: str
    query: str
    detail: str

    def paint(self) -> tuple[QImage, float]:
        # Only rerasterize text when the selection or search actually changes.
        image = QImage(768, 416, RGBA)
        image.fill(Qt.GlobalColor.transparent)
        with QPainter(image) as p:
            p.setPen(Qt.GlobalColor.white)
            header = QFont("Noto Sans")
            header.setBold(True)
            header.setPixelSize(26)
            header.setLetterSpacing(QFont.SpacingType.AbsoluteSpacing, 6)
            p.setFont(header)
            p.drawText(54, 72, self.scope)
            font = QFont("Noto Serif Display")
            font.setItalic(True)
            font.setWeight(QFont.Weight.Medium)
            font.setPixelSize(152)
            metrics = QFontMetricsF(font)
            bounds = metrics.tightBoundingRect(self.title)
            width = max(1., bounds.width(), metrics.horizontalAdvance(self.title))
            size = int(152 * min(1., 632 / width, 116 / max(1., bounds.height())))
            font.setPixelSize(max(60, size))
            p.setFont(font)
            metrics = QFontMetricsF(font)
            name = metrics.elidedText(self.title, Qt.TextElideMode.ElideRight, 641)
            bounds = metrics.tightBoundingRect(name)
            p.drawText(QPointF(20 - bounds.left(), 164 - bounds.center().y()), name)
            header.setLetterSpacing(QFont.SpacingType.AbsoluteSpacing, 0)
            header.setPixelSize(32)
            header.setBold(False)
            p.setFont(header)
            if self.query:
                query = p.fontMetrics().elidedText(self.query, Qt.TextElideMode.ElideLeft, 610)
                p.drawText(20, 315, query)
                p.fillRect(25 + p.fontMetrics().horizontalAdvance(query), 288, 3, 33, Qt.GlobalColor.white)
            if self.detail:
                header.setPixelSize(25)
                p.setFont(header)
                info = p.fontMetrics().elidedText(self.detail, Qt.TextElideMode.ElideRight, 635)
                p.drawText(20, 371 if self.query else 311, info)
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
    """One compositing pass. The local artwork is never part of public dotfiles."""

    def __init__(self) -> None:
        self.vao = int(gl.glGenVertexArrays(1))
        gl.glBindVertexArray(self.vao)
        fragment = Path(__file__).with_name('app_picker.frag').read_text(encoding='utf-8')
        self.program = compileProgram(compileShader(VERTEX, gl.GL_VERTEX_SHADER),
                                      compileShader(fragment, gl.GL_FRAGMENT_SHADER))
        gl.glUseProgram(self.program)
        self.uniform = {name: gl.glGetUniformLocation(self.program, name) for name in (
            'art', 'icons', 'labels', 'viewport', 'origin', 'px', 'time', 'opened', 'closed',
            'kick', 'travel', 'titleOffset', 'titleWidth', 'hasArt', 'darkBackdrop', 'count',
            'lenses', 'optics')}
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

    def draw(self, width: int, height: int, motion: Motion, lenses: list[Lens], caption: Caption,
             icon_keys: dict[int, str], pixmap: Callable[[int], QPixmap], running: set[int],
             *, dark_backdrop: bool = False) -> None:
        gl.glViewport(0, 0, width, height)
        gl.glUseProgram(self.program)
        gl.glBindVertexArray(self.vao)
        if self.caption != caption:
            labels, self.title_width = caption.paint()
            self._replace(2, labels)
            self.caption = caption
        if not self.textures[1] or any(key not in self.rows for key in icon_keys.values()):
            atlas = QImage(ICON_SIZE, ROWS * ICON_SIZE, RGBA)
            atlas.fill(Qt.GlobalColor.transparent)
            self.rows.clear()
            with QPainter(atlas) as p:
                p.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform)
                for i, key in icon_keys.items():
                    row = len(self.rows)
                    self.rows[key] = row
                    pm = pixmap(i)
                    p.drawPixmap(QRectF(0, row * ICON_SIZE, ICON_SIZE, ICON_SIZE), pm, QRectF(pm.rect()))
            self._replace(1, atlas)
        for unit, texture in enumerate(self.textures):
            gl.glActiveTexture(gl.GL_TEXTURE0 + unit)
            gl.glBindTexture(gl.GL_TEXTURE_2D, texture)
        u = self.uniform
        scale, left, top = layout(width, height)
        gl.glUniform2f(u['viewport'], width, height)
        gl.glUniform2f(u['origin'], left, top)
        gl.glUniform1f(u['px'], 1. / scale)
        gl.glUniform1f(u['time'], motion.seconds)
        gl.glUniform1f(u['opened'], motion.opened)
        gl.glUniform1f(u['closed'], motion.closed)
        gl.glUniform1f(u['travel'], motion.offset)
        gl.glUniform1f(u['kick'], motion.kick)
        gl.glUniform1f(u['titleOffset'], motion.offset - lenses[-1].distance if lenses else 0.)
        gl.glUniform1f(u['titleWidth'], self.title_width)
        gl.glUniform1i(u['hasArt'], self.has_art)
        gl.glUniform1i(u['darkBackdrop'], dark_backdrop)
        gl.glUniform1i(u['count'], len(lenses))
        for slot, lens in enumerate(lenses):
            gl.glUniform4f(u['lenses'] + slot, lens.x, lens.y, lens.radius, lens.focus)
            gl.glUniform4f(u['optics'] + slot, lens.alpha, lens.tension,
                           self.rows[icon_keys[lens.index]], lens.index in running)
        gl.glDrawArrays(gl.GL_TRIANGLES, 0, 3)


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
