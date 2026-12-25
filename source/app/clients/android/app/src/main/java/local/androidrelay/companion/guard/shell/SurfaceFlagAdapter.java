package local.androidrelay.companion.guard.shell;

import android.view.SurfaceControl;
import android.os.IBinder;
import java.lang.reflect.Method;

final class SurfaceFlagAdapter {
    private final GuardSurfaceOwner<Root> owner;

    SurfaceFlagAdapter(SurfaceControl surface) throws ReflectiveOperationException {
        owner = new GuardSurfaceOwner<>(new SurfaceOperations(surface));
    }

    void exclude(boolean enabled) throws ReflectiveOperationException { owner.exclude(enabled); }
    void promoteToDisplayRoot() throws ReflectiveOperationException { owner.promote(); }
    void detach() { owner.detach(); }

    private static final class Root {
        final SurfaceControl surface;
        final int stack;
        Root(SurfaceControl surface, int stack) { this.surface = surface; this.stack = stack; }
    }

    private static final class SurfaceOperations implements GuardSurfaceOwner.Operations<Root> {
        private final SurfaceControl surface;
        private final Method skip;
        private final Method trusted;
        SurfaceOperations(SurfaceControl surface) throws ReflectiveOperationException {
            this.surface = surface;
            skip = SurfaceControl.Transaction.class.getMethod("setSkipScreenshot", SurfaceControl.class, boolean.class);
            trusted = SurfaceControl.Transaction.class.getMethod("setTrustedOverlay", SurfaceControl.class, boolean.class);
        }
        public void exclude(Root root, boolean enabled) throws ReflectiveOperationException {
            try (SurfaceControl.Transaction transaction = new SurfaceControl.Transaction()) {
                skip.invoke(transaction, surface, enabled);
                trusted.invoke(transaction, surface, true);
                if (root != null) {
                    skip.invoke(transaction, root.surface, enabled);
                    trusted.invoke(transaction, root.surface, true);
                }
                transaction.apply();
            }
        }
        public Root prepareRoot() throws ReflectiveOperationException {
            if (android.os.Build.VERSION.SDK_INT < 34) throw new NoSuchMethodException("unsupported_android");
            Object binder = Class.forName("android.os.ServiceManager").getMethod("getService", String.class).invoke(null, "display");
            Object displayManager = Class.forName("android.hardware.display.IDisplayManager$Stub")
                .getMethod("asInterface", IBinder.class).invoke(null, binder);
            Object display = Class.forName("android.hardware.display.IDisplayManager")
                .getMethod("getDisplayInfo", int.class).invoke(displayManager, 0);
            int stack = display.getClass().getField("layerStack").getInt(display);
            Class<?> builderType = Class.forName("android.view.SurfaceControl$Builder");
            Object builder = builderType.getConstructor().newInstance();
            builderType.getMethod("setName", String.class).invoke(builder, "Android Relay physical protection root");
            builderType.getMethod("setContainerLayer").invoke(builder);
            return new Root((SurfaceControl) builderType.getMethod("build").invoke(builder), stack);
        }
        public void publish(Root root) throws ReflectiveOperationException {
            if (android.os.Build.VERSION.SDK_INT < 34) throw new NoSuchMethodException("unsupported_android");
            try (SurfaceControl.Transaction transaction = new SurfaceControl.Transaction()) {
                SurfaceControl.Transaction.class.getMethod("setLayerStack", SurfaceControl.class, int.class)
                    .invoke(transaction, root.surface, root.stack);
                transaction.setLayer(root.surface, Integer.MAX_VALUE).setVisibility(root.surface, true)
                    .reparent(surface, root.surface).setPosition(surface, 0, 0)
                    .setLayer(surface, 0).setVisibility(surface, true);
                SurfaceControl.Transaction.class.getMethod("setMatrix", SurfaceControl.class,
                    float.class, float.class, float.class, float.class).invoke(transaction, surface, 1f, 0f, 0f, 1f);
                trusted.invoke(transaction, root.surface, true);
                transaction.apply();
            }
        }
        public void detach(Root root) {
            try (SurfaceControl.Transaction transaction = new SurfaceControl.Transaction()) {
                transaction.setVisibility(surface, false).reparent(surface, null);
                if (root != null && root.surface.isValid())
                    transaction.setVisibility(root.surface, false).reparent(root.surface, null);
                transaction.apply();
            } catch (RuntimeException ignored) { }
            finally { if (root != null) discard(root); }
        }
        public void discard(Root root) { root.surface.release(); }
    }
}
