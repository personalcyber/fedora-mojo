# fedora-mojo

A custom Fedora Atomic (bootc) desktop image, built on Fedora COSMIC Atomic, for a small fleet of laptops — including repurposed Chromebooks — joined to a shared FreeIPA domain for centralized identity and group-based privilege gating.

## Language

**ArtCraft**:
A suite of open-source, Rust-based creative and office applications (e.g. WordCraft, GridCraft, DeckCraft, PdfCraft, PhotoCraft, VectorCraft, FilmCraft), distributed as native Linux apps and installable from the FlatPark Flatpak remote, which this image preconfigures (no ArtCraft app is preinstalled).
_Avoid_: Askcraft (dictation typo)

**Brew group**:
A FreeIPA-managed Unix group whose membership grants a user a private, fully isolated Homebrew installation on this image.
_Avoid_: Homebrew group

**cosmic-greeter-mojo fork**:
This project's rebuild of `cosmic-greeter-daemon`, patched to list FreeIPA/SSSD domain users on the login screen (with their own theme and wallpaper once they have signed in on the machine, ADR-0008) and to hide configured local accounts from it. The `cosmic-greeter` frontend is rebuilt from the same source with a separate lock-screen security patch (ADR-0005). Configured via `/etc/cosmic-greeter-mojo.toml` (`excluded_users`, `freeipa_enabled`); see ADR-0004.
_Avoid_: confusing this with `/etc/greetd/cosmic-greeter.toml`, which is greetd's own unrelated session-launch config.

**Tablet mode**:
The state of a 2-in-1 convertible whose screen is folded back flat, as reported by the kernel's `SW_TABLET_MODE` switch (or, on Chromebooks without one, made from the EC's hinge angle). In tablet mode libinput turns off the built-in keyboard and touchpad, and the image's tablet-mode helper pops up COSMIC's on-screen keyboard (`cosmic-osk`) on text fields and rotates the screen; see ADR-0010.
_Avoid_: tablet (alone, which libinput uses for drawing tablets and styluses), OSK mode
