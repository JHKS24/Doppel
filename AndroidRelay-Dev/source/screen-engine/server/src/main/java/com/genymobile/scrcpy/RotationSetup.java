package com.genymobile.scrcpy;
import java.util.function.BooleanSupplier;
final class RotationSetup {
    private final BooleanSupplier connect;
    private boolean ready;

    RotationSetup(BooleanSupplier connect) { this.connect = connect; }

    synchronized boolean ensure() {
        if (!ready) ready = connect.getAsBoolean();
        return ready;
    }

    synchronized void failed() { ready = false; }
}
