-- ---------------------------------------------------------------------------
-- Top-level W3DMaterial builders.
--
-- These used to live nested inside cfW3DImporter, hidden ~1000 lines into a
-- 3200-line function. Pulled out so they're navigable and testable. They take
-- the W3DMaterial-plugin availability flag explicitly (see ::w3dMatlAvailable
-- probed in `rltMain open` / cfW3DImporter entry) rather than each setProperty
-- being individually wrapped in `try (...) catch ()`. If the plugin isn't
-- registered they return undefined immediately; callers already handle that.
-- ---------------------------------------------------------------------------

-- Per-triangle W3D surface type (W3dTriStruct.Attributes) is per-FACE in the
-- file but per-MATERIAL in Max (the W3DMaterial "Surface Type" combo). max2w3d.dle
-- exports one surface type per material and stamps it onto every face using that
-- material (w3dexport.cpp: face.SurfaceType = W3DMaterial::GetSurfaceType()). To
-- round-trip it we pick the dominant (most common) surface type across a mesh's
-- faces and set it on the built material. Returns 0 (Light Metal / default) for an
-- empty or undefined face array. Ties resolve to the first-seen value.
fn w3dDominantSurfaceType faces =
(
	if faces == undefined or faces.count == 0 do return 0
	local seen = #()    -- surface-type values
	local cnts = #()    -- parallel counts
	for f in faces do
	(
		local st = f.attrs
		if st == undefined do st = 0
		local ix = findItem seen st
		if ix == 0 then ( append seen st; append cnts 1 )
		else cnts[ix] += 1
	)
	local bestIx = 1
	for k = 2 to cnts.count do ( if cnts[k] > cnts[bestIx] do bestIx = k )
	return seen[bestIx]
)

-- W3D shader -> W3DMaterial blend mode: 0=Opaque 1=Add 2=Multiply
-- 3=MultiplyAndAdd 4=Screen 5=AlphaBlend 6=AlphaTest 7=AlphaTestAndBlend
-- 8=Custom. alphaTest is checked before the opaque/add patterns because the
-- AlphaTest preset has the same src/dst as Opaque.
fn w3dShaderBlendMode sh =
(
	if sh == undefined do return 0
	if (sh.srcBlend == 2) and (sh.destBlend == 5) do return (if sh.alphaTest != 0 then 7 else 5)
	if sh.alphaTest != 0 do return 6
	if (sh.srcBlend == 1) and (sh.destBlend == 0) do return 0
	if (sh.srcBlend == 1) and (sh.destBlend == 1) do return 1
	if (sh.srcBlend == 0) and (sh.destBlend == 2) do return 2
	if (sh.srcBlend == 1) and (sh.destBlend == 2) do return 3
	if (sh.srcBlend == 1) and (sh.destBlend == 3) do return 4
	8
)

fn w3dBlendModeLabel bm =
(
	#("Opaque", "Add", "Multiply", "MultiplyAndAdd", "Screen", "AlphaBlend", "AlphaTest", "AlphaTestAndBlend", "Custom")[bm + 1]
)

-- When two shaders share a mesh/sub-material, keep the more expressive mode:
-- Add > AlphaTestAndBlend > AlphaBlend > AlphaTest > anything else > Opaque.
fn w3dStrongerBlendMode a b =
(
	for bm in #(1, 7, 5, 6) do if a == bm or b == bm do return bm
	if a == 0 then b else a
)

-- First shader that produces blend mode `bm`; undefined when none does.
fn w3dShaderForBlendMode shaders bm =
(
	if shaders != undefined do
		for sh in shaders do if (w3dShaderBlendMode sh) == bm do return sh
	undefined
)

-- Everything that makes two single-pass materials different. vmName alone is
-- not enough: Renegade assets reuse names like "silo_top" for other textures.
fn w3dMaterialKey vm texFile blendMode sh txInfo =
(
	(vm.vmName as string) + "|" + (texFile as string) + "|" + (blendMode as string) + "|" + \
		(vm.vmInfo as string) + "|" + (vm.vmArgs0 as string) + "|" + (vm.vmArgs1 as string) + "|" + \
		(sh as string) + "|" + (if txInfo == undefined then "0" else (txInfo.attrs as string))
)

-- These helpers must stay ABOVE their callers: MAXScript treats a name that is
-- not defined yet as an undefined local, and only a reload in the same session
-- hides that.
fn _w3dSetPassProp m baseName suffix value =
(
	-- Suffixed param names are only defined for the pass indices the plugin
	-- exposes. A typo or a plugin built without pass 4 paramblocks is a real
	-- bug, not something to silently swallow -- but we don't want one bad
	-- param to abort the whole material build, so we catch+log per call.
	local nm = (baseName + suffix) as Name
	try ( setProperty m nm value )
	catch ( format "*** [W3DMatl] setProperty % failed (value=%)\n" nm value )
)

-- Copy the file's exact shader state over the blend-mode preset, so settings a
-- preset can't express (depth write off, detail blending, Custom blends) survive
-- re-export. The enums in w3dmaterial.h have the same values as the file's.
fn _w3dApplyShader m sfx sh =
(
	if sh == undefined do return false
	_w3dSetPassProp m "blendmodesrc" sfx sh.srcBlend
	_w3dSetPassProp m "blendmodedest" sfx sh.destBlend
	_w3dSetPassProp m "customblendwritezbuffer" sfx (sh.depthMask != 0)
	_w3dSetPassProp m "alphatest" sfx (sh.alphaTest != 0)
	_w3dSetPassProp m "depthcmp" sfx sh.depthCompare
	_w3dSetPassProp m "prigradient" sfx sh.priGradient
	_w3dSetPassProp m "secgradient" sfx (sh.secGradient != 0)
	_w3dSetPassProp m "detailcolour" sfx sh.detailColorFunc
	_w3dSetPassProp m "detailalpha" sfx sh.detailAlphaFunc
	true
)

-- W3D_CHUNK_TEXTURE_INFO attributes -> W3DMaterial per-stage texture toggles
-- (v21.12). Only the ATTRIBUTES word is mapped -- AnimType/FrameCount/FrameRate
-- are vestigial in BOTH engines (Renegade animates textures via UV mapper args,
-- which we already import). Flag values from w3d_file.h; param names from
-- w3dmaterial.cpp (stage0publish/clampu/clampv/nolod/resize/alphabitmap/
-- passhint, stage1* variants, _p2/_p3/_p4 pass suffixes).
-- MIP_LEVELS (0x00C0) has no W3DMaterial param, so it cannot round-trip --
-- record the loss in the import summary rather than dropping it silently.
fn _w3dApplyTexInfo m sfx stageIdx txInfo =
(
	if txInfo == undefined or txInfo.attrs == undefined do return false
	local a = txInfo.attrs
	if a == 0 do return true
	local stg = "stage" + (stageIdx as string)
	if (bit.and a 0x0001) != 0 do _w3dSetPassProp m (stg + "publish") sfx true
	if (bit.and a 0x0002) != 0 do _w3dSetPassProp m (stg + "resize") sfx true
	if (bit.and a 0x0004) != 0 do _w3dSetPassProp m (stg + "nolod") sfx true
	if (bit.and a 0x0008) != 0 do _w3dSetPassProp m (stg + "clampu") sfx true
	if (bit.and a 0x0010) != 0 do _w3dSetPassProp m (stg + "clampv") sfx true
	if (bit.and a 0x0020) != 0 do _w3dSetPassProp m (stg + "alphabitmap") sfx true
	local hint = bit.and (bit.shift a -8) 0xFF
	if hint != 0 do _w3dSetPassProp m (stg + "passhint") sfx hint
	if (bit.and a 0x00C0) != 0 and w3dSkippedContent != undefined do
		append w3dSkippedContent "texture mip-level flags (W3DTEXTURE_MIP_LEVELS) -- no W3DMaterial param, dropped on re-export"
	true
)

-- Set the W3DMaterial "Surface Type" combo (0..27) via the wwSetSurfaceType
-- MAXScript primitive exposed by max2w3d.dle. No-op (caught) if the primitive
-- isn't registered in the installed DLL, so an older plugin degrades gracefully.
fn _w3dApplySurfaceType m surfaceType =
(
	if m == undefined or surfaceType == undefined do return false
	try ( wwSetSurfaceType m surfaceType; true )
	catch ( format "*** [W3DMatl] wwSetSurfaceType failed (value=%) -- older max2w3d.dle?\n" surfaceType; false )
)

fn buildW3DMatl matName vm texFile blendMode w3dMatlAvailable surfaceType:0 txInfo: srcShader: =
(
	if not w3dMatlAvailable do return undefined
	local m = undefined
	try ( m = W3DMaterial name:matName ) catch ( m = undefined )
	if m == undefined do return undefined

	-- vertex material colors / opacity / shininess. Guarded: the stage-mapping
	-- block below already checks vm.vmInfo != undefined, but these lines used to
	-- dereference it unconditionally first, making that guard dead code -- a
	-- VERTEX_MATERIAL chunk without a VERTEX_MATERIAL_INFO sub-chunk now degrades
	-- to plugin defaults instead of throwing.
	if vm.vmInfo != undefined do
	(
		setProperty m #ambientcolour vm.vmInfo.ambient
		setProperty m #diffusecolour vm.vmInfo.diffuse
		setProperty m #specularcolour vm.vmInfo.specular
		setProperty m #emissivecolour vm.vmInfo.emissive
		setProperty m #opacity vm.vmInfo.opacity
		setProperty m #shininess vm.vmInfo.shininess
		setProperty m #translucency vm.vmInfo.translucency
	)

	-- stage0/stage1 mapping types come from W3D vmInfo.attrs bitfield:
	-- bits 16-23 = stage0Mapping, bits 8-15 = stage1Mapping. The mapper-args
	-- strings live in vmArgs0/vmArgs1.
	if vm.vmInfo != undefined do
	(
		local attrsVal = vm.vmInfo.attrs
		local stage0Map = bit.and (bit.shift attrsVal -16) 0xFF
		local stage1Map = bit.and (bit.shift attrsVal -8) 0xFF
		setProperty m #stage0mapping stage0Map
		setProperty m #stage1mapping stage1Map
	)
	if vm.vmArgs0 != undefined and vm.vmArgs0 != "" do
		setProperty m #stage0mappingargs vm.vmArgs0
	if vm.vmArgs1 != undefined and vm.vmArgs1 != "" do
		setProperty m #stage1mappingargs vm.vmArgs1

	-- W3D doesn't carry these; apply sensible defaults.
	setProperty m #stage0mappinguvchannel 1
	setProperty m #stage1mappinguvchannel 1
	setProperty m #speculartodiffuse false

	-- blend mode comes straight from the W3D shader classification
	setProperty m #blendmode blendMode
	setProperty m #alphatest (blendMode == 6 or blendMode == 7)

	-- additive (Add): don't write to z-buffer, force alphatest off, set src/dst = One/One
	if blendMode == 1 do
	(
		setProperty m #customblendwritezbuffer false
		setProperty m #alphatest false
		setProperty m #blendmodesrc 1  -- One
		setProperty m #blendmodedest 1 -- One
	)
	-- alpha blend (5) and alpha-test+blend (7): set src/dst = SrcAlpha / OneMinusSrcAlpha
	-- The plugin's blendmode dropdown sometimes doesn't auto-fill these; write them explicitly.
	if (blendMode == 5) or (blendMode == 7) do
	(
		setProperty m #customblendwritezbuffer false
		setProperty m #blendmodesrc 2  -- SrcAlpha
		setProperty m #blendmodedest 5 -- OneMinusSrcAlpha
	)

	if srcShader != unsupplied do _w3dApplyShader m "" srcShader

	-- stage 0 texture
	if texFile != undefined and texFile != "" do
	(
		setProperty m #stage0texenabled true
		try ( setProperty m #stage0texturemap (bitmaptex filename:texFile) )
		catch ( format "*** [buildW3DMatl] bitmaptex failed for %\n" texFile )
		setProperty m #stage0display true -- show in viewport
	)

	-- TEXTURE_INFO attributes for stage 0 (clamp/publish/NoLOD/...; v21.12)
	if txInfo != unsupplied and txInfo != undefined do
		_w3dApplyTexInfo m "" 0 txInfo

	-- per-material W3D surface type (per-face in the file; dominant value passed in)
	_w3dApplySurfaceType m surfaceType

	return m
)

fn buildMultiPassW3DMatl matName vmList texList tex1List bmList w3dMatlAvailable surfaceType:0 txInfoList: txInfo1List: shaderList: =
(
	-- Builds a single W3DMaterial with native multi-pass support.
	-- Requires a max2w3d.dle build where pass 2/3/4 ParamBlock2 declarations have
	-- suffixed param internal-names (_p2/_p3/_p4); pass 1 keeps bare names. See
	-- src/w3dmaxtools/Source/w3dmaterial.cpp -> W3DMAT_PASS_PARAMS macro.
	if not w3dMatlAvailable do return undefined
	local nPasses = vmList.count
	if nPasses < 1 or nPasses > 4 do return undefined
	local m = undefined
	try ( m = W3DMaterial name:matName ) catch ( m = undefined )
	if m == undefined do return undefined
	-- Set pass count first (lives on PassCountBlock, exposed as #passcount)
	setProperty m #passcount nPasses
	local suffixes = #("", "_p2", "_p3", "_p4")
	-- Pick the best pass for viewport display.
	-- Priority 1: stage0 mapping == UV (0). Priority 2 (tiebreaker): opaque blend mode (0).
	-- A pass without a stage0 texture is skipped; stage1-only passes are never chosen.
	local displayPassIdx = 0
	local displayPassIsUV = false
	local displayPassIsOpaque = false
	for p = 1 to nPasses do
	(
		if texList[p] != undefined and texList[p] != "" do
		(
			local vm = vmList[p]
			local stage0Map = 0
			if vm.vmInfo != undefined do
				stage0Map = bit.and (bit.shift vm.vmInfo.attrs -16) 0xFF
			local isUV = (stage0Map == 0)
			local isOpaque = (bmList[p] == 0)
			local isBetter = (displayPassIdx == 0)
			if not isBetter do
			(
				if isUV and not displayPassIsUV then
					isBetter = true
				else if isUV and displayPassIsUV and isOpaque and not displayPassIsOpaque then
					isBetter = true
			)
			if isBetter do
			(
				displayPassIdx = p
				displayPassIsUV = isUV
				displayPassIsOpaque = isOpaque
			)
		)
	)
	for p = 1 to nPasses do
	(
		local sfx = suffixes[p]
		local vm = vmList[p]
		local tex0 = texList[p]
		local tex1 = tex1List[p]
		local blendMode = bmList[p]
		-- vertex material colors / opacity / shininess (guarded for the same
		-- reason as buildW3DMatl: vm.vmInfo can legitimately be absent)
		if vm.vmInfo != undefined do
		(
			_w3dSetPassProp m "ambientcolour" sfx vm.vmInfo.ambient
			_w3dSetPassProp m "diffusecolour" sfx vm.vmInfo.diffuse
			_w3dSetPassProp m "specularcolour" sfx vm.vmInfo.specular
			_w3dSetPassProp m "emissivecolour" sfx vm.vmInfo.emissive
			_w3dSetPassProp m "opacity" sfx vm.vmInfo.opacity
			_w3dSetPassProp m "shininess" sfx vm.vmInfo.shininess
			_w3dSetPassProp m "translucency" sfx vm.vmInfo.translucency
		)
		if vm.vmInfo != undefined do
		(
			local attrsVal = vm.vmInfo.attrs
			local stage0Map = bit.and (bit.shift attrsVal -16) 0xFF
			local stage1Map = bit.and (bit.shift attrsVal -8) 0xFF
			_w3dSetPassProp m "stage0mapping" sfx stage0Map
			_w3dSetPassProp m "stage1mapping" sfx stage1Map
		)
		if vm.vmArgs0 != undefined and vm.vmArgs0 != "" do
			_w3dSetPassProp m "stage0mappingargs" sfx vm.vmArgs0
		if vm.vmArgs1 != undefined and vm.vmArgs1 != "" do
			_w3dSetPassProp m "stage1mappingargs" sfx vm.vmArgs1
		_w3dSetPassProp m "stage0mappinguvchannel" sfx 1
		_w3dSetPassProp m "stage1mappinguvchannel" sfx 1
		_w3dSetPassProp m "speculartodiffuse" sfx false
		_w3dSetPassProp m "blendmode" sfx blendMode
		_w3dSetPassProp m "alphatest" sfx (blendMode == 6 or blendMode == 7)
		if blendMode == 1 do
		(
			_w3dSetPassProp m "customblendwritezbuffer" sfx false
			_w3dSetPassProp m "alphatest" sfx false
			_w3dSetPassProp m "blendmodesrc" sfx 1
			_w3dSetPassProp m "blendmodedest" sfx 1
		)
		if (blendMode == 5) or (blendMode == 7) do
		(
			_w3dSetPassProp m "customblendwritezbuffer" sfx false
			_w3dSetPassProp m "blendmodesrc" sfx 2
			_w3dSetPassProp m "blendmodedest" sfx 5
		)
		if shaderList != unsupplied do _w3dApplyShader m sfx shaderList[p]
		if tex0 != undefined and tex0 != "" do
		(
			_w3dSetPassProp m "stage0texenabled" sfx true
			try ( _w3dSetPassProp m "stage0texturemap" sfx (bitmaptex filename:tex0) )
			catch ( format "*** [buildMultiPassW3DMatl] bitmaptex failed for stage0 %\n" tex0 )
			if p == displayPassIdx do
				_w3dSetPassProp m "stage0display" sfx true
		)
		if tex1 != undefined and tex1 != "" do
		(
			_w3dSetPassProp m "stage1texenabled" sfx true
			try ( _w3dSetPassProp m "stage1texturemap" sfx (bitmaptex filename:tex1) )
			catch ( format "*** [buildMultiPassW3DMatl] bitmaptex failed for stage1 %\n" tex1 )
		)
		-- TEXTURE_INFO attributes per pass/stage (clamp/publish/NoLOD/...; v21.12)
		if txInfoList != unsupplied and txInfoList != undefined and txInfoList[p] != undefined do
			_w3dApplyTexInfo m sfx 0 txInfoList[p]
		if txInfo1List != unsupplied and txInfo1List != undefined and txInfo1List[p] != undefined do
			_w3dApplyTexInfo m sfx 1 txInfo1List[p]
	)

	-- per-material W3D surface type (lives on the shared SurfaceTypeBlock, not per-pass)
	_w3dApplySurfaceType m surfaceType

	return m
)

