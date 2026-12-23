import QtQuick
import qs.Common
import qs.DCommon.Common
import qs.DCommon.Widgets
import qs.Modules.Sysmon

// A limit's ring: Dux's circular progress (its battery screen's), its stroke scaled to the ring as Dux's
// monitor rings scale theirs, the track a quiet tone of the ring's own color with a gap between the two.
// The ring waves while work is running on its account, as Dux's battery ring does while charging: Dux
// itself keeps an almost empty or almost full ring smooth, and all of them with reduced motion.
Item {
    id: ring

    property real value: 0
    property bool busy: false
    property color ringColor: Theme.primary
    property color trackColor: Theme.withAlpha(ringColor, Theme.stateLayerDrag)
    property real strokeWidth: Theme.spacingXS + Theme.spacingXXS
    property alias startAngle: progress.startAngle
    property alias spanAngle: progress.spanAngle
    // Room for text: inside the stroke and the wave, waving or not, so the text keeps its size
    readonly property real innerSize: Math.max(0, Math.min(width, height) - (strokeWidth + progress.maxWaveAmplitude) * 2)
    default property alias content: center.data

    DCircularWavyProgress {
        id: progress
        // The wave's height and length keep Dux's proportions to the stroke
        readonly property real strokeScale: ring.strokeWidth / Style.circularWavyProgressStrokeWidth
        property real shown: Math.max(0, Math.min(1, ring.value))
        anchors.fill: parent
        progress: shown
        strokeWidth: ring.strokeWidth
        trackStrokeWidth: ring.strokeWidth
        gapSize: Theme.spacingXS
        color: ring.ringColor
        trackColor: ring.trackColor
        wavy: ring.busy && !Theme.reduceMotion
        maxWaveAmplitude: Style.circularWavyProgressWaveAmplitude * strokeScale / 2
        wavelength: Style.circularWavyProgressWavelength * strokeScale
        waveSpeed: wavelength / 2

        MeterBehavior on shown {}
    }
    Item {
        id: center
        anchors.fill: parent
    }
}
