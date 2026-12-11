-- RS Loader: baixa e executa, em ordem, RS Toolkit -> RS Actions -> RS Keeper (repo Ramos243/ragdoll-soccer-toolkit)
local BASE = "https://raw.githubusercontent.com/Ramos243/ragdoll-soccer-toolkit/main/"
local FILES = { "RagdollSoccer_Toolkit.lua", "RagdollSoccer_Actions.lua", "RagdollSoccer_Keeper.lua" }

for _, name in ipairs(FILES) do
	local okGet, src = pcall(function()
		return game:HttpGet(BASE .. name)
	end)
	if not okGet or type(src) ~= "string" or #src < 100 then
		warn("RS Loader: falha ao baixar " .. name .. ": " .. tostring(src))
	else
		local fn, err = loadstring(src)
		if not fn then
			warn("RS Loader: erro de sintaxe em " .. name .. ": " .. tostring(err))
		else
			local okRun, runErr = pcall(fn)
			if not okRun then
				warn("RS Loader: erro ao executar " .. name .. ": " .. tostring(runErr))
			end
		end
	end
end
