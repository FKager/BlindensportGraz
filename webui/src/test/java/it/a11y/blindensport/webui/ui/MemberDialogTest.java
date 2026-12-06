package it.a11y.blindensport.webui.ui;

import com.github.mvysny.kaributesting.v10.MockVaadin;
import com.vaadin.flow.component.Component;
import com.vaadin.flow.component.button.Button;
import com.vaadin.flow.component.checkbox.Checkbox;
import com.vaadin.flow.component.html.H3;
import com.vaadin.flow.component.textfield.TextField;
import it.a11y.blindensport.webui.members.MemberApplication;
import it.a11y.blindensport.webui.members.MemberHealth;
import it.a11y.blindensport.webui.members.MemberRecord;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

import java.util.concurrent.atomic.AtomicReference;
import java.util.stream.Stream;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertSame;
import static org.junit.jupiter.api.Assertions.assertTrue;

/**
 * "Neues Mitglied": only the name is required, "Mitglied des Grazer VSC"
 * starts off and the club fields appear only once it is ticked.
 */
class MemberDialogTest {
    private final AtomicReference<MemberRecord> saved = new AtomicReference<>();
    private final AtomicReference<MemberApplication> savedApplication = new AtomicReference<>();

    @BeforeEach
    void setUp() {
        MockVaadin.setup();
    }

    @AfterEach
    void tearDown() {
        MockVaadin.tearDown();
    }

    private MemberDialog newMemberDialog() {
        return new MemberDialog(null, MemberApplication.EMPTY, MemberHealth.EMPTY, true, true,
                (record, writePrivate, application, health) -> {
                    saved.set(record);
                    savedApplication.set(application);
                });
    }

    private static Stream<Component> all(Component root) {
        return Stream.concat(Stream.of(root), root.getChildren().flatMap(MemberDialogTest::all));
    }

    /** Visible when it and every parent up to the dialog are visible. */
    private static boolean shown(Component component, Component root) {
        for (Component c = component; c != null && c != root; c = c.getParent().orElse(null)) {
            if (!c.isVisible()) {
                return false;
            }
        }
        return true;
    }

    private static <T extends Component> T labelled(Component root, Class<T> type, String label) {
        return all(root).filter(type::isInstance).map(type::cast)
                .filter(c -> label.equals(c.getElement().getProperty("label")))
                .findFirst().orElseThrow(() -> new AssertionError("no field " + label));
    }

    private static H3 heading(Component root, String text) {
        return all(root).filter(H3.class::isInstance).map(H3.class::cast)
                .filter(h -> text.equals(h.getText())).findFirst().orElseThrow();
    }

    /** Footer buttons sit in the dialog's element tree, not its component children. */
    private static Stream<com.vaadin.flow.dom.Element> elements(com.vaadin.flow.dom.Element root) {
        return Stream.concat(Stream.of(root), root.getChildren().flatMap(MemberDialogTest::elements));
    }

    private static Button button(MemberDialog dialog, String text) {
        return elements(dialog.getElement()).map(e -> e.getComponent().orElse(null))
                .filter(Button.class::isInstance).map(Button.class::cast)
                .filter(b -> text.equals(b.getText())).findFirst().orElseThrow();
    }

    @Test
    void aNewEntryShowsTheClubFieldsOnlyForClubMembers() {
        MemberDialog dialog = newMemberDialog();
        Checkbox gvsc = all(dialog).filter(Checkbox.class::isInstance).map(Checkbox.class::cast).findFirst().orElseThrow();
        assertFalse(gvsc.getValue());
        assertFalse(shown(labelled(dialog, TextField.class, "Mitgliedsnummer"), dialog));
        assertFalse(shown(labelled(dialog, TextField.class, "Behinderungsklasse"), dialog));
        assertFalse(shown(heading(dialog, "Beitrittserklärung Grazer VSC"), dialog));
        assertTrue(shown(labelled(dialog, TextField.class, "Telefon"), dialog));

        gvsc.setValue(true);
        assertTrue(shown(labelled(dialog, TextField.class, "Mitgliedsnummer"), dialog));
        assertTrue(shown(labelled(dialog, TextField.class, "Behinderungsklasse"), dialog));
        assertTrue(shown(heading(dialog, "Beitrittserklärung Grazer VSC"), dialog));
    }

    @Test
    void aNameIsEnoughAndHiddenClubFieldsAreNotSaved() {
        MemberDialog dialog = newMemberDialog();
        Checkbox gvsc = all(dialog).filter(Checkbox.class::isInstance).map(Checkbox.class::cast).findFirst().orElseThrow();
        labelled(dialog, TextField.class, "Vorname").setValue("Anna");
        labelled(dialog, TextField.class, "Nachname").setValue("Muster");
        gvsc.setValue(true);
        labelled(dialog, TextField.class, "Mitgliedsnummer").setValue("42");
        labelled(dialog, TextField.class, "Staatsbürgerschaft").setValue("AT");
        gvsc.setValue(false);

        button(dialog, "Speichern").click();

        MemberRecord record = saved.get();
        assertEquals("Anna", record.firstName());
        assertEquals("Muster", record.lastName());
        assertFalse(record.memberOfGVSC());
        assertEquals("", record.memberNumber());
        assertSame(MemberApplication.EMPTY, savedApplication.get());
    }

    @Test
    void withoutANameNothingIsSaved() {
        MemberDialog dialog = newMemberDialog();
        labelled(dialog, TextField.class, "Vorname").setValue("Anna");
        button(dialog, "Speichern").click();
        assertEquals(null, saved.get());
    }
}
