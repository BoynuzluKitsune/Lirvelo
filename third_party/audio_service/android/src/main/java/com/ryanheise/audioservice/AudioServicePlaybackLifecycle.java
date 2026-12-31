package com.ryanheise.audioservice;

/**
 * Pure state machine governing {@link AudioService}'s playing flag,
 * processing state, and foreground notification lifecycle.
 */
public final class AudioServicePlaybackLifecycle {
    public static final class Transition {
        public final boolean enterPlaying;
        public final boolean exitPlaying;
        public final boolean stopService;
        public final boolean updateNotification;

        public Transition(
            boolean enterPlaying,
            boolean exitPlaying,
            boolean stopService,
            boolean updateNotification
        ) {
            this.enterPlaying = enterPlaying;
            this.exitPlaying = exitPlaying;
            this.stopService = stopService;
            this.updateNotification = updateNotification;
        }
    }

    private boolean playing = false;
    private AudioProcessingState processingState = AudioProcessingState.idle;
    private boolean notificationCreated = false;

    public boolean isPlaying() {
        return playing;
    }

    public AudioProcessingState getProcessingState() {
        return processingState;
    }

    public boolean isNotificationCreated() {
        return notificationCreated;
    }

    public void markNotificationCreated() {
        notificationCreated = true;
    }

    public void reset() {
        playing = false;
        processingState = AudioProcessingState.idle;
        notificationCreated = false;
    }

    public Transition onSetState(
        AudioProcessingState nextProcessingState,
        boolean nextPlaying,
        boolean notificationChanged
    ) {
        final boolean wasPlaying = this.playing;
        final AudioProcessingState oldState = this.processingState;

        if (nextProcessingState == AudioProcessingState.idle) {
            final boolean stopService = oldState != AudioProcessingState.idle;
            final boolean exitPlaying = !stopService && wasPlaying;
            this.playing = false;
            this.processingState = AudioProcessingState.idle;
            return new Transition(false, exitPlaying, stopService, false);
        }

        this.processingState = nextProcessingState;
        this.playing = nextPlaying;
        final boolean enterPlaying = !wasPlaying && nextPlaying;
        final boolean exitPlaying = wasPlaying && !nextPlaying;
        final boolean updateNotification = !enterPlaying && notificationChanged;
        return new Transition(enterPlaying, exitPlaying, false, updateNotification);
    }
}
