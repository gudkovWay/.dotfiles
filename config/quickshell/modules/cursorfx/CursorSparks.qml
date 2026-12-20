import QtQuick
import QtQuick.Particles
import qs.services

// Loaded lazily by CursorFx only when Settings.cursorTrail === "sparks",
// keeping libQt6QuickParticles out of process memory in comet/off modes.
ParticleSystem {
    id: sparks

    required property real cx
    required property real cy
    required property bool here
    required property color tint
    required property bool active

    anchors.fill: parent
    running: active

    ImageParticle {
        source: "qrc:///particleresources/glowdot.png"
        color: sparks.tint
        colorVariation: 0.08
        alpha: 0
        entryEffect: ImageParticle.Scale
    }

    Emitter {
        id: emitter

        property real lastX: 0
        property real lastY: 0
        property real speed: 0

        x: sparks.cx
        y: sparks.cy
        enabled: sparks.here && speed > 0.5
        emitRate: Math.min(400, 40 + speed * 12)
        lifeSpan: 700
        lifeSpanVariation: 300
        size: 14
        endSize: 2
        sizeVariation: 6
        velocity: AngleDirection {
            angleVariation: 360
            magnitude: 30
            magnitudeVariation: 25
        }
        acceleration: PointDirection {
            y: 40
        }

        FrameAnimation {
            running: sparks.running
            onTriggered: {
                const d = Math.hypot(sparks.cx - emitter.lastX, sparks.cy - emitter.lastY);
                emitter.speed = emitter.speed * 0.6 + d * 0.4;
                emitter.lastX = sparks.cx;
                emitter.lastY = sparks.cy;
            }
        }
    }
}
