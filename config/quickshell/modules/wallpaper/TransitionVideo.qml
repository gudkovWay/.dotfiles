import QtQuick
import QtMultimedia

// Loaded lazily by WallpaperTransition only when transitioning to a video wallpaper,
// so QtMultimedia / FFmpeg / CUDA are never initialized at shell startup.
Video {
    id: vid

    signal frameReady(real pos, real dur)

    fillMode: VideoOutput.PreserveAspectCrop
    loops: MediaPlayer.Infinite
    muted: true
    autoPlay: true
    onPositionChanged: {
        if (position > 0)
            frameReady(position, duration);
    }
}
