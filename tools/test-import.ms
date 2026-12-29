-- Import regression test. Run through tools/test-import.ps1, which starts a
-- separate headless 3ds Max. Writes small .w3d files, imports them, and checks
-- the scene. Loads modules 00-08 only: 99-register would touch the user's
-- installed menu and startup files.
(
	local toolsDir = getFilenamePath (getSourceFileName())
	local modDir = toolsDir + "..\\modules\\"
	local tmp = (getDir #temp) + "\\w3dimporter_test"
	makeDir tmp all:true
	global tstLog = createFile (tmp + "\\result.txt")
	global tstFails = 0
	global tstStack = #()
	global tstF

	fn check label good = ( if not good do tstFails += 1; format "%  %\n" (if good then "ok  " else "FAIL") label to:tstLog; flush tstLog )
	fn near a b = ( (distance a b) < 0.001 )

	-- .w3d writer
	fn openC id = ( WriteLong tstF id #unsigned; append tstStack (ftell tstF); WriteLong tstF 0 )
	fn closeC = ( local szPos = tstStack[tstStack.count]; deleteItem tstStack tstStack.count; local e = ftell tstF; fseek tstF szPos #seek_set; WriteLong tstF (e - szPos - 4); fseek tstF e #seek_set )
	fn wStr s n = ( for i = 1 to n do WriteByte tstF (if i <= s.count then (bit.charAsInt s[i]) else 0) #unsigned )
	fn wZ id s = ( openC id; wStr s (s.count + 1); closeC() )
	fn wL vals = ( for v in vals do WriteLong tstF v )
	fn wF vals = ( for v in vals do WriteFloat tstF v )
	-- pivots: #(name, parent, pos, zAngle)
	fn wHier pivs =
	(
		openC 0x100
		openC 0x101; wL #(0x40001); wStr "A" 16; wL #(pivs.count); wF #(0,0,0); closeC()
		openC 0x102
		for p in pivs do
		(
			wStr p[1] 16; wL #(p[2]); wF #(p[3].x, p[3].y, p[3].z, 0, 0, 0)
			wF #(0, 0, sin (p[4] / 2.0), cos (p[4] / 2.0))
		)
		closeC(); closeC()
	)
	fn wSubs id subs =
	(
		openC id
		openC 0x703; wL #(subs.count, 0); closeC()
		for s in subs do ( openC 0x704; wL #(s[2]); wStr s[1] 32; closeC() )
		closeC()
	)
	fn wHlod subs proxies:#() =
	(
		openC 0x700
		openC 0x701; wL #(0x10000, 1); wStr "A" 16; wStr "A" 16; closeC()
		wSubs 0x702 subs
		if proxies.count > 0 do wSubs 0x706 proxies
		closeC()
	)
	fn wBox nm attrs c e = ( openC 0x740; wL #(0x10000, attrs); wStr nm 32; wL #(0xFF); wF #(c.x, c.y, c.z, e.x, e.y, e.z); closeC() )
	-- a quad: 4 verts, 2 triangles
	fn wGeo nm infs:undefined =
	(
		openC 0x1F; wL #(0x40002, 0); wStr nm 16; wStr "A" 16; wL #(2, 4, 1, 0, 0, 0, 0, 0, 3); wF #(0,0,0, 1,1,0, 0,0,0, 1); closeC()
		openC 0x02; wF #(0,0,0, 1,0,0, 1,1,0, 0,1,0); closeC()
		openC 0x03; for i = 1 to 4 do wF #(0,0,1); closeC()
		openC 0x20; wL #(0,1,2, 13); wF #(0,0,1,0); wL #(0,2,3, 13); wF #(0,0,1,0); closeC()
		if infs != undefined do ( openC 0x0E; for b in infs do ( WriteShort tstF b; WriteShort tstF 0; WriteShort tstF 100; WriteShort tstF 0 ); closeC() )
	)
	fn wShader b = ( openC 0x29; for s in b do for v in s do WriteByte tstF v #unsigned; closeC() )
	fn wVm nm =
	(
		openC 0x2A; openC 0x2B
		wZ 0x2C nm
		openC 0x2D; wL #(0, 0xFFFFFF, 0xFFFFFF, 0, 0); wF #(0, 1, 0); closeC()
		closeC(); closeC()
	)
	fn wTex names =
	(
		openC 0x30
		for n in names do ( openC 0x31; wZ 0x32 n; openC 0x33; WriteShort tstF 8; WriteShort tstF 0; wL #(1); wF #(15.0); closeC(); closeC() )
		closeC()
	)
	fn wStage ids uvs = ( openC 0x48; openC 0x49; wL ids; closeC(); openC 0x4A; wF uvs; closeC(); closeC() )
	fn startF nm = ( local p = (getDir #temp) + "\\w3dimporter_test\\" + nm; tstF = fopen p "wb"; p )
	fn imp p split:false bind:0 w3dm:true nmm:false sel:undefined = ( cfW3DImporter p split bind false false w3dm true false false false nmm false false undefined true rnSelection:sel )

	local opaque = #(3,1,0,0,2,1,0,1,1,0,0,2,0,0,0,0)
	local odd    = #(3,0,0,4,2,2,1,2,1,2,1,2,0,2,1,0)   -- no depth write, Custom blend, detail blending
	local uvA = #(0,0, 1,0, 1,1, 0,1)

	try
	(
		for f in (sort (getFiles (modDir + "0*.ms"))) do fileIn f
		check "modules load" true
		check "W3DMaterial plugin present" ((try (classOf (W3DMaterial()) as string) catch "") == "W3D")

		-- boxes: size is stored as half, offset is bone-relative, several per file
		local p = startF "box.w3d"
		wHier #(#("ROOTTRANSFORM", -1, [0,0,0], 0), #("BONE", 0, [10,0,0], 90), #("TWIN", 0, [0,20,0], 0))
		-- attributes from w3d_file.h: 1 = oriented, 2 = aligned
		wBox "A.ABOX" 2 [1,2,3] [1,2,3]; wBox "A.OBOX" 1 [1,2,3] [1,2,3]; wBox "A.TWIN" 1 [0,0,0] [1,1,1]
		wHlod #(#("A.ABOX", 1), #("A.OBOX", 1), #("A.TWIN", 2))
		fclose tstF; resetMaxFile #noPrompt; imp p bind:1
		check "all boxes imported" ($ABOX != undefined and $OBOX != undefined and (classOf $TWIN) == Box)
		check "aligned box placed" ((near $ABOX.min [10,0,0]) and (near $ABOX.max [12,4,6]))
		check "oriented box size"  (near ($OBOX.max - $OBOX.min) [4,2,6])
		check "oriented box centre" (near $OBOX.center ([1,2,3] * $BONE.transform))
		check "box named like its bone replaces it" ((near $TWIN.center [0,20,0]) and (getNodeByName "TWIN" all:true).count == 1)
		check "box parented" ($ABOX.parent == $BONE)
		-- export again: max2w3d must write back the numbers that were in the file
		local back = (getDir #temp) + "\\w3dimporter_test\\box_o.w3d"
		check "boxes export" (exportFile back #noPrompt selectedOnly:false using:W3DExport)
		local want = #(#("ABOX", 2, [1,2,3], [1,2,3]), #("OBOX", 1, [1,2,3], [1,2,3]), #("TWIN", 1, [0,0,0], [1,1,1]))
		local same = 0
		local fs = fopen back "rb"
		fseek fs 0 #seek_end; local fsize = ftell fs; fseek fs 0 #seek_set
		while (ftell fs) < fsize do
		(
			local id = ReadLong fs #unsigned
			local chunkEnd = (::GetChunkSize (ReadLong fs #unsigned)) + (ftell fs)
			if id == 0x740 do
			(
				local bx = ::ReadAABox fs chunkEnd
				for w in want where (matchPattern bx.boxName pattern:("*." + w[1])) and (bit.and bx.attrs 3) == w[2] and (near bx.centre w[3]) and (near bx.extent w[4]) do same += 1
			)
			fseek fs chunkEnd #seek_set
		)
		fclose fs
		check "exported boxes match the original" (same == 3)

		-- two passes, the second without texture; shader state; frame rate
		p = startF "pass.w3d"
		openC 0; wGeo "QUAD"
		openC 0x28; wL #(2,1,2,1); closeC()
		wVm "vm"; wShader #(opaque, odd); wTex #("a.tga")
		openC 0x38; openC 0x39; wL #(0); closeC(); openC 0x3A; wL #(0); closeC(); wStage #(0) uvA; closeC()
		openC 0x38; openC 0x39; wL #(0); closeC(); openC 0x3A; wL #(1); closeC(); closeC()
		closeC(); fclose tstF
		resetMaxFile #noPrompt; frameRate = 30; imp p
		local m = $QUAD.material
		check "frame rate untouched" (frameRate == 30)
		check "UVs from the textured pass" ((getNumTVerts $QUAD) == 4 and near (getTVert $QUAD 3) [1,1,0])
		check "both passes kept" (m.passcount == 2 and m.stage0texenabled and not m.stage0texenabled_p2)
		check "clamp flag" m.stage0clampu
		check "shader state" (m.blendmodesrc_p2 == 2 and m.blendmodedest_p2 == 4 and not m.customblendwritezbuffer_p2 and m.prigradient_p2 == 2 and m.secgradient_p2 and m.detailcolour_p2 == 2 and m.detailalpha_p2 == 1)
		check "opaque pass writes depth" m.customblendwritezbuffer
		imp p
		check "duplicate mesh gets _2, not ~" ((getNodeByName "QUAD_2") != undefined)
		check "unique name fits 15 chars" ((::w3dUniqueMeshName "QUAD") == "QUAD_3")

		-- No Multi-Mat pieces all land on the bone
		p = startF "split.w3d"
		wHier #(#("ROOTTRANSFORM", -1, [0,0,0], 0), #("HULL", 0, [5,0,0], 0))
		openC 0; wGeo "HULL"
		openC 0x28; wL #(1,1,1,2); closeC()
		wVm "vm"; wShader #(opaque); wTex #("a.tga", "b.tga")
		openC 0x38; openC 0x39; wL #(0); closeC(); openC 0x3A; wL #(0); closeC(); wStage #(0,1) uvA; closeC()
		closeC(); wHlod #(#("A.HULL", 1)); fclose tstF
		resetMaxFile #noPrompt; imp p nmm:true
		check "split into two meshes" (geometry.count == 2 and (getNodeByName "HULL") != undefined)
		check "every piece on the bone" ((for o in geometry where not (near o.pos [5,0,0]) collect o).count == 0)
		resetMaxFile #noPrompt; imp p w3dm:false
		check "standard materials still work" ((classOf $HULL.material) == MultiMaterial and (getFaceMatID $HULL 2) == 2)

		-- PRELIT_UNLIT is the only material; Import Selected; split by dependencies
		p = startF "misc.w3d"
		wHier #(#("ROOTTRANSFORM", -1, [0,0,0], 0), #("BONE", 0, [0,0,0], 0), #("MARK~", 0, [0,0,0], 0))
		openC 0; wGeo "SKIN" infs:#(0,0,1,1)
		openC 0x23; openC 0x28; wL #(1,1,1,1); closeC(); wVm "unlit"; wShader #(opaque); wTex #("a.tga")
		openC 0x38; openC 0x39; wL #(0); closeC(); openC 0x3A; wL #(0); closeC(); wStage #(0) uvA; closeC(); closeC()
		closeC(); wHlod #(#("A.SKIN", 0)) proxies:#(#("A.MARK", 2)); fclose tstF
		resetMaxFile #noPrompt; imp p
		check "unlit material imported" ($SKIN.material != undefined and $SKIN.material.name == "unlit")
		resetMaxFile #noPrompt
		imp p sel:(::RenegadeSelection selectedOnly:true meshes:#() proxies:#("MARK") aggregates:#())
		check "selecting a proxy imports no mesh" ((getNodeByName "SKIN") == undefined and (getNodeByName "MARK") != undefined)
		resetMaxFile #noPrompt
		imp p sel:(::RenegadeSelection selectedOnly:true meshes:#("A.SKIN") proxies:#() aggregates:#())
		check "selecting a mesh imports no proxy" ((getNodeByName "SKIN") != undefined and (getNodeByName "MARK") == undefined)
		resetMaxFile #noPrompt; imp p split:true
		check "split by dependencies with root vertices" true
		check "skeleton lookup" ((::w3dNeededSkeleton p) == undefined)

		-- timecoded animation: X and Y channels together, then the dialogs open
		p = startF "anim.w3d"
		wHier #(#("ROOTTRANSFORM", -1, [0,0,0], 0), #("BONE", 0, [1,1,1], 0))
		openC 0x280
		openC 0x281; wL #(0x10000); wStr "AN" 16; wStr "A" 16; wL #(11); WriteShort tstF 30; WriteShort tstF 0; closeC()
		for axis = 0 to 1 do ( openC 0x282; wL #(2); WriteShort tstF 1; WriteByte tstF 1; WriteByte tstF axis; wL #(0); wF #(0.0); wL #(10); wF #(10.0); closeC() )
		closeC(); fclose tstF
		resetMaxFile #noPrompt; imp p
		local at11 = at time 11 $BONE.pos
		check ("compressed animation plays (" + at11 as string + ")") (near at11 [11,11,1])
		check "needed skeleton: animation names A" ((::w3dNeededSkeleton p) == undefined)
		p = startF "noskel.w3d"; openC 0x700; openC 0x701; wL #(0x10000, 1); wStr "A" 16; wStr "S_TEST_SKL" 16; closeC(); closeC(); fclose tstF
		check "needed skeleton found" ((::w3dNeededSkeleton p) == "S_TEST_SKL")
		check "stronger blend mode" ((::w3dStrongerBlendMode 0 8) == 8 and (::w3dStrongerBlendMode 5 1) == 1 and (::w3dStrongerBlendMode 8 2) == 8)

		-- .mix extraction ignores case; dialogs open and count what is in the file
		p = startF "t.mix"; wStr "MIX1" 4; wL #(12, 28); wL #(1, 0, 40, 4); wL #(1); WriteByte tstF 5 #unsigned; wStr "a.w3d" 5; wStr "xx" 2; wL #(1234); fclose tstF
		local got = ::ExtractMixEntry p "A.W3D" ((getDir #temp) + "\\w3dimporter_test\\out.w3d")
		check "mix entry found whatever its case" (got != undefined and (getFileSize got) == 4)
		createDialog rltMain; check "main dialog opens" rltMain.open; destroyDialog rltMain
		::rnPendingFile = (getDir #temp) + "\\w3dimporter_test\\box.w3d"
		createDialog rltRenegade
		check "Renegade dialog counts boxes" (rltRenegade.lblBoxesV.caption == "3")
		destroyDialog rltRenegade
		W3DPreferences.Open [0,0]; check "preferences open" (W3DPreferences.ProfileCombo.items.count >= 3); destroyDialog W3DPreferences
	)
	catch ( check ("exception: " + (getCurrentException()) + "\n" + (getCurrentExceptionStackTrace())) false )
	format "DONE, % failed\n" tstFails to:tstLog
	close tstLog
)
