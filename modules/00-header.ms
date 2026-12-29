-- w3d importer --
-- scripted by coolfile (his original called itself "version 3.1") --
-- msn: coolfile_cn@hotmail.com --
-- edited and augmented by NDC --
-- edited by tria --
-- credits: Seagle & Sloth --

-- Single source of truth for the importer version. Everything that displays
-- a version reads this: the rltMain window title (set in its open handler)
-- and the cfW3DImporter debug banner. Bump it with any non-trivial logic
-- change so the loaded copy is identifiable from the log.
global W3DImporterVersion = "v21.14"

-- Declared before any code that mentions them; see "Forward declarations" below.
global rltMain
global rltMainMenu

-- Reload helper: a runtime error inside cfW3DImporter can leave the rollout's
-- event-handler thread stuck, making every button in the dialog unresponsive.
-- The dialog itself can't recover from this (its own handlers are dead), so
-- recovery has to come from outside. Type `w3di.reload()` into the MAXScript
-- Listener after a crash and it'll tear the dialog down and rebuild it from a
-- clean state. (`w3di` is a struct used as a namespace so we can write
-- `w3di.reload`. `w3d` itself is reserved by 3dsmax.)
struct W3DImporterNamespace ( fn reload =
(
	try ( destroyDialog rltMain ) catch ()
	createDialog rltMain menu:rltMainMenu
))
global w3di = W3DImporterNamespace()

-- Forward declarations: these globals are assigned further down the file
-- (W3DImporterInit at ~line 5341, rnPendingFile at ~line 6182) but are
-- referenced inside function/rollout bodies defined above those assignments
-- (cfW3DImporter at ~line 1853, rltMain handler at ~line 6177). Manual
-- `Evaluate All` from the editor tolerates this because the whole buffer
-- runs in one shared scope; but 3ds Max's scripts/startup/ autoload
-- compiles function bodies before the later assignments execute, capturing
-- the names as undefined locals. Forward-declaring them here binds the
-- global slots up front so both paths behave identically.
global W3DImporterInit
global rnPendingFile
-- Skipped-content collector (v21.12): chunk readers in 02-chunkreader.ms
-- append human-readable notes here when they skip data the engines consume
-- (lightmap prelit, DIG, adaptive-delta anim, emitters, dazzles, ...);
-- cfW3DImporter resets it per import and prints a deduplicated summary at the
-- end, so dropped content is visible instead of silent. Forward-declared for
-- the same autoload reason as the names above (readers compile before the
-- assignment in cfW3DImporter executes).
global w3dSkippedContent
-- true when the last cfW3DImporter call was stopped with ESC; the batch loop
-- reads it so an aborted, half-built scene isn't merged into the next file.
global w3dImportAborted
-- reference table for adaptive delta motion channels --
deltaTable = #()

-- Cached W3DMaterial plugin availability. Probed once by `rltMain open`
-- (the rollout open handler) and, as a fallback, by cfW3DImporter on entry
-- when the rollout has not been opened (batch path). The two material
-- builder functions short-circuit when this is false, so a missing plugin
-- produces a clear "falling back to Standard materials" log line instead of
-- ~30 silent setProperty failures further down.
global w3dMatlAvailable = undefined

-- Duplicate-name disambiguation for MARKERS (proxies / aggregates).
-- Renegade's convention for repeated placeholder objects is a trailing "~NN":
-- the exporter turns any node whose name contains '~' into an HLOD proxy entry
-- and cuts the name at the '~', so "GDI SPAWNER~01" still refers to
-- "GDI SPAWNER". Never use this for real geometry -- a mesh with '~' in its
-- name is exported as an EMPTY proxy. Meshes use w3dUniqueMeshName below.
-- Case-insensitive because the exporter upper-cases W3D names.
fn w3dUniqueNodeName baseName =
(
	if (getNodeByName baseName exact:true ignoreCase:true) == undefined then baseName
	else
	(
		local result = baseName
		local n = 1
		do
		(
			result = baseName + "~" + (formattedPrint n format:"02d")
			n += 1
		)
		while (getNodeByName result exact:true ignoreCase:true) != undefined
		result
	)
)

-- Same idea for real geometry: "HULL", "HULL_2", "HULL_3"... The base is
-- trimmed so the result still fits W3D's 15 usable characters; the exporter
-- cuts longer names, which would make them collide again.
fn w3dUniqueMeshName baseName =
(
	local result = baseName
	local n = 2
	while (getNodeByName result exact:true ignoreCase:true) != undefined do
	(
		local suffix = "_" + (n as string)
		local keep = amin baseName.count (15 - suffix.count)
		result = (substring baseName 1 keep) + suffix
		n += 1
	)
	result
)

-- Make `obj` stand in for `pivot`: same place in the hierarchy, same children,
-- same name. Used when a W3D mesh or box shares its bone's name -- on export
-- one node then is both the bone and the geometry.
fn w3dTakeOverPivot obj pivot cleanName =
(
	obj.parent = pivot.parent
	obj.rotation = pivot.rotation  -- rotation before pos: setting it moves the node
	obj.pos = pivot.pos
	for c = pivot.children.count to 1 by -1 do
		if pivot.children[c] != undefined do pivot.children[c].parent = obj
	delete pivot                   -- frees the name first
	obj.name = cleanName
)

