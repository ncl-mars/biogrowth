"""BioGrowth kit: Import / Publish the bg_* nodes of a SOP network.

The kit file is $BIOGROWTH/networks/biogrowth_kit.cpio (Houdini's Save Items to File format).
Called by the Tab menu tools in $BIOGROWTH/toolbar/biogrowth.shelf, with the tool's kwargs.

  Import  - loads the kit into the current network, centred in the view, and selects it.
            Refuses if the network already holds a bg_* node (kit nodes reference each other by name).
  Publish - saves every bg_* node of /obj/SCA to the kit file, after a confirmation listing the nodes
            and any reference that points outside them. Only from the lab scene ($BIOGROWTH/../biogrowth.hiplc),
            saved: the lab is the master, and the kit must match the committed scene.
"""
import os

import hou
import toolutils

PREFIX = 'bg_'
KIT_FILE = 'networks/biogrowth_kit.cpio'
LAB_FILE = '../biogrowth.hiplc'   # relative to $BIOGROWTH (hou/package)
LAB_NETWORK = '/obj/SCA'
TITLE = 'BioGrowth'


class KitError(Exception):
    pass


def kit_path():
    root = hou.getenv('BIOGROWTH')
    if not root:
        raise KitError('$BIOGROWTH is not set: the BioGrowth package is not loaded.')
    return os.path.join(root, KIT_FILE).replace('\\', '/')


def _same_file(a, b):
    return os.path.normcase(os.path.normpath(a)) == os.path.normcase(os.path.normpath(b))


def _check_lab(net):
    """Publish only from the saved lab scene, in its BioGrowth network."""
    lab = os.path.normpath(os.path.join(hou.getenv('BIOGROWTH'), LAB_FILE)).replace('\\', '/')
    if not _same_file(hou.hipFile.path(), lab):
        raise KitError('Publish works only from the lab scene:\n%s\n\nThis scene is\n%s\n\nThe lab is the master: '
                       'bring the change into the lab (copy / paste the nodes), then publish from there.'
                       % (lab, hou.hipFile.path()))
    if net.path() != LAB_NETWORK:
        raise KitError('Publish from %s (the lab\'s BioGrowth network), not %s.' % (LAB_NETWORK, net.path()))
    if hou.hipFile.hasUnsavedChanges():
        raise KitError('The lab has unsaved changes. Save it first, so the kit matches the saved scene.')


def _network(kwargs):
    pane = toolutils.activePane(kwargs)
    if not isinstance(pane, hou.NetworkEditor):
        pane = hou.ui.paneTabOfType(hou.paneTabType.NetworkEditor)
    if pane is None:
        raise KitError('No network editor found.')
    net = pane.pwd()
    if net.childTypeCategory() != hou.sopNodeTypeCategory():
        raise KitError('Go inside a SOP network (a Geometry node) first.')
    return pane, net


def _kit_nodes(net):
    return sorted((n for n in net.children() if n.name().startswith(PREFIX)), key=lambda n: n.name())


def _names(nodes):
    return '\n  '.join(n.name() for n in nodes)


def _message(text, severity=hou.severityType.Message):
    hou.ui.displayMessage(text, title=TITLE, severity=severity)


def import_kit(kwargs):
    try:
        pane, net = _network(kwargs)
        path = kit_path()
    except KitError as e:
        _message(str(e), hou.severityType.Error)
        return
    if not os.path.isfile(path):
        _message('No kit file yet:\n%s\n\nPublish the kit from the lab scene first.' % path, hou.severityType.Error)
        return
    present = _kit_nodes(net)
    if present:
        _message('%s already holds BioGrowth nodes:\n  %s\n\nImport refused: kit nodes reference each other '
                 'by name. Delete or rename these first.' % (net.path(), _names(present)), hou.severityType.Error)
        return

    before = set(net.children())
    warning = None
    with hou.undos.group('BioGrowth: Import Kit'):
        try:
            net.loadItemsFromFile(path)
        except hou.LoadWarning as w:
            warning = w.instanceMessage()
        new = sorted((n for n in net.children() if n not in before), key=lambda n: n.name())
        if not new:
            _message('Nothing was loaded from\n%s' % path, hou.severityType.Error)
            return
        # Centre the kit in the view, keeping its layout; select it.
        xs = [n.position()[0] for n in new]
        ys = [n.position()[1] for n in new]
        c = pane.visibleBounds().center()
        shift = (c[0] - (min(xs) + max(xs)) / 2, c[1] - (min(ys) + max(ys)) / 2)
        for i, n in enumerate(new):
            n.move(shift)
            n.setSelected(True, clear_all_selected=(i == 0))

    entries = [n for n in new if not n.inputConnections()]
    text = 'Imported %d nodes into %s:\n  %s' % (len(new), net.path(), _names(new))
    if entries:
        text += '\n\nPlug your geometry into:\n  %s' % _names(entries)
    if warning:
        text += '\n\nLoad warnings:\n%s' % warning
    _message(text, hou.severityType.Warning if warning else hou.severityType.Message)


def publish_kit(kwargs):
    try:
        pane, net = _network(kwargs)
        path = kit_path()
        _check_lab(net)
    except KitError as e:
        _message(str(e), hou.severityType.Error)
        return
    nodes = _kit_nodes(net)
    if not nodes:
        _message('No %s* node in %s: nothing to publish.' % (PREFIX, net.path()), hou.severityType.Error)
        return

    # References from the kit to nodes outside it would break in another scene.
    roots = [n.path() + '/' for n in nodes]
    outside = set()
    for n in nodes:
        for r in n.references(include_children=True):
            if not any((r.path() + '/').startswith(k) for k in roots):
                outside.add('%s -> %s' % (n.name(), r.path()))

    text = 'Publish %d nodes from %s:\n  %s\n\nto %s\n(overwrites the kit file)' % (
        len(nodes), net.path(), _names(nodes), path)
    if outside:
        text += '\n\nReferences outside the kit - they will break in another scene:\n  ' + '\n  '.join(sorted(outside))
    severity = hou.severityType.Warning if outside else hou.severityType.Message
    # NoConfirmType: no "Don't ask me again" box (the default ties it to Houdini's own overwrite-file prompts).
    if not hou.ui.displayConfirmation(text, severity=severity, title=TITLE, suppress=hou.confirmType.NoConfirmType):
        return
    os.makedirs(os.path.dirname(path), exist_ok=True)
    net.saveItemsToFile(nodes, path)
    _message('Published %d nodes to\n%s' % (len(nodes), path))
