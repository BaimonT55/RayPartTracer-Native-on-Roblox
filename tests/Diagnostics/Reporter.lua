--!strict
local HttpService = game:GetService("HttpService")
local Reporter = {}

local function cell(value: any): string
	-- v13: string.gsub returns TWO values (text, count); the parentheses keep only the text
	return (string.gsub(tostring(value), "|", "\\|"))
end

function Reporter.Emit(report: any): string
	local json = HttpService:JSONEncode(report)
	local lines = {
		"# RayPartTracer v13 Diagnostic Report",
		"",
		"Generated: " .. cell(report.generatedAt or "NOT RECORDED"),
		"",
		"All unexecuted Studio checks remain NOT RUN; no measurements are inferred.",
		"",
		"| ID | Status | Details |",
		"|---|---|---|",
	}
	for _, row in report.results or {} do
		table.insert(lines, ("| %s | %s | %s |"):format(
			cell(row.id or "measurement"),
			cell(row.status or "NOT RUN"),
			cell(row.summary or row.material or "")
		))
	end
	local markdown = table.concat(lines, "\n")
	print(markdown)
	print("RPT_DIAGNOSTIC_JSON_BEGIN")
	print(json)
	print("RPT_DIAGNOSTIC_JSON_END")
	return markdown .. "\n\n```json\n" .. json .. "\n```\n"
end

return Reporter
