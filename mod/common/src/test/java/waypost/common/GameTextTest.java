package waypost.common;

import static org.junit.jupiter.api.Assertions.assertEquals;

import java.util.List;
import org.junit.jupiter.api.Test;

class GameTextTest {
    private final GameText text = GameText.load();

    private String death(String key, String... args) {
        return text.death(key, List.of(args), "in English", "Alex"::equals);
    }

    @Test
    void deathsAreTranslatedLikeInTheApp() {
        assertEquals("Sam 被仙人掌刺死了", death("death.attack.cactus", "Sam"));
        assertEquals("in English", death("death.attack.unheard", "Sam"));
        assertEquals("in English", text.death(null, null, "in English", name -> false));
        // Too few arguments for the template.
        assertEquals("in English", death("death.attack.arrow", "Sam"));
    }

    @Test
    void mobsAreTranslatedButNotPlayersOfTheSameName() {
        assertEquals("Sam 被殭屍射死了", death("death.attack.arrow", "Sam", "Zombie"));
        assertEquals("Sam 被 Alex 射死了", death("death.attack.arrow", "Sam", "Alex"));
        // The one who died is the first argument, which is never a mob.
        assertEquals("Zombie 被仙人掌刺死了", death("death.attack.cactus", "Zombie"));
        assertEquals("Sam 被 100%1$s 射死了", death("death.attack.arrow", "Sam", "100%1$s"));
    }

    @Test
    void advancementsAreTranslated() {
        assertEquals("石器時代", text.advancement("advancements.story.mine_stone.title", "Stone Age"));
        assertEquals("Stone Age", text.advancement("advancements.unheard", "Stone Age"));
        assertEquals("Stone Age", text.advancement(null, "Stone Age"));
    }
}
