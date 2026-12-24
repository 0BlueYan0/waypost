package de.erdbeerbaerlp.dcintegration.common.util;

import java.util.UUID;

/** Stands in for the interface of the same name in dcintegration 3.0.7. */
public interface McServerInterface {
    boolean playerHasPermissions(UUID player, MinecraftPermission... permissions);
}
