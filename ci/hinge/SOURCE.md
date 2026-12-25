# hinge

Folds an iPhone Duo simulator from a script (`simctl` has no command for it): it posts the same event inside the
simulator as the hinge slider in Xcode's Device Hub, and reads the angle back. By Artem Novichkov, MIT licence
(LICENSE), copied unchanged from https://github.com/artemnovichkov/hinge, commit 8dd901d (24 Dec 2026),
`skills/hinge/scripts/`. A copy rather than a download, so a build never runs code nobody here has read. The interface
it uses is private: a new Xcode may break it, and `duo-fold.sh` then says so.
