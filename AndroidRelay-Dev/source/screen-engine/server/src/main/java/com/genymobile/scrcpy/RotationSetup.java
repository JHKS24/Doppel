package com.genymobile.scrcpy;
import java.util.function.LongSupplier;
import java.util.function.BooleanSupplier;
final class RotationSetup {
 private final LongSupplier now; private final BooleanSupplier connect;
 private boolean ready; private long retryAt;
 RotationSetup(LongSupplier now, BooleanSupplier connect) { this.now=now; this.connect=connect; }
 synchronized boolean ensure() {
  if (ready) return true;
  if (now.getAsLong() < retryAt) return false;
  ready=connect.getAsBoolean();
  if (!ready) retryAt=now.getAsLong()+1000;
  return ready;
 }
 synchronized void failed() { ready=false; retryAt=now.getAsLong()+1000; }
}
