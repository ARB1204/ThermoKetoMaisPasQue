Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module "$PSScriptRoot/TestHarness.psm1" -Force
Import-Module "$PSScriptRoot/../modules/RecipeStore.psm1" -Force
Import-Module "$PSScriptRoot/../modules/OllamaExtractor.psm1" -Force

Describe 'OllamaExtractor' {
    It 'selects qwen2.5:7b before coder/llama models and skips embed models' {
        $stubGet = {
            param($Url)
            return @{
                models = @(
                    @{ name = 'nomic-embed-text:latest' },
                    @{ name = 'qwen2.5-coder:7b' },
                    @{ name = 'llama3.1:8b' },
                    @{ name = 'qwen2.5:7b' }
                )
            }
        }
        $selected = Select-OllamaModel -BaseUrl 'http://127.0.0.1:11434' -HttpGet $stubGet
        Assert-Equal $selected 'qwen2.5:7b'

        $stubNoQwen = {
            param($Url)
            return @{ models = @(@{ name = 'nomic-embed-text:latest' }, @{ name = 'qwen2.5-coder:7b' }, @{ name = 'llama3.1:8b' }) }
        }
        Assert-Equal (Select-OllamaModel -HttpGet $stubNoQwen) 'llama3.1:8b'
    }

    It 'rejects table-of-contents pages and accepts genuine recipe excerpts' {
        $toc = @"
Table des matières
Velouté de brocoli ............ 12
Saumon vapeur Varoma .......... 18
Poulet curry céto ............. 24
Tarte amandine ................ 31
"@
        Assert-False (Test-LikelyRecipeText $toc) 'TOC with dotted leaders should be rejected'

        $recipe = @"
Velouté de brocoli au Thermomix
Ingrédients :
500 g de brocoli
400 ml d'eau
20 g de beurre
Préparation :
Mettre le brocoli et l'eau dans le bol, cuire 15 min / 100°C / vitesse 1 puis mixer 30 sec vitesse 8.
"@
        Assert-True (Test-LikelyRecipeText $recipe) 'Genuine recipe should be accepted'
    }

    It 'pairs PDF pages only for genuine recipe continuations (smart pairing)' {
        $pageA = @"
Velouté de brocoli
Ingrédients :
500 g de brocoli
400 ml d'eau
30 g de beurre
Préparation :
Mettre les bouquets de brocoli dans le bol du Thermomix et hacher 5 sec vitesse 5.
"@
        $pageBNewRecipe = @"
Saumon au Varoma
Ingrédients :
4 pavés de saumon
500 ml d'eau
1 citron
Préparation :
Cuire 18 min température Varoma vitesse 1.
"@
        $pageBContinuation = @"
Ajouter le beurre et la crème, puis mixer 1 min vitesse 8 jusqu'à obtenir une texture veloutée.
Goûter, rectifier l'assaisonnement et servir bien chaud avec des graines de courge.
"@
        Assert-False (Test-ShouldPairPdfPages -CurrentText $pageA -NextText $pageBNewRecipe) 'Should not merge two separate recipes'
        Assert-True (Test-ShouldPairPdfPages -CurrentText $pageA -NextText $pageBContinuation) 'Should merge recipe continuation'
    }

    It 'parses fenced JSON, prose-wrapped JSON, and salvages truncated JSON streams' {
        $fenced = '```json' + "`n" + '{"recipes":[{"title":"Soupe"}]}' + "`n" + '```'
        $p1 = ConvertFrom-LenientOllamaJson $fenced
        Assert-Equal @($p1.recipes).Count 1
        Assert-Equal $p1.recipes[0].title 'Soupe'

        $prose = 'Voici le résultat : {"recipes":[{"title":"Saumon"}]} Bon appétit !'
        $p2 = ConvertFrom-LenientOllamaJson $prose
        Assert-Equal $p2.recipes[0].title 'Saumon'

        $truncated = '{"recipes":[{"title":"Recette Complete","ingredients":[{"name":"Eau","qty":100,"unit":"ml"}],"steps":[{"instruction":"Chauffer","timeSec":60,"temp":"100°C","speed":"1","reverse":false}]},{"title":"Recette Tronquee","ingredients":[{"name":"Beur'
        $p3 = ConvertFrom-LenientOllamaJson $truncated
        Assert-Equal @($p3.recipes).Count 1
        Assert-Equal $p3.recipes[0].title 'Recette Complete'
    }

    It 'extracts normalized recipes via Invoke-OllamaExtract, retries transient errors, and propagates persistent connection errors' {
        $attempt = 0
        $stubRetryOk = {
            param($Url, $Body, $TimeoutSec)
            $script:attempt++
            if ($script:attempt -eq 1) {
                throw [System.Net.Http.HttpRequestException]::new('Connection reset')
            }
            return @{
                response = '{"recipes":[{"title":"Velouté de brocoli","isKeto":true,"servings":4,"prepTimeMin":5,"cookTimeMin":15,"ingredients":[{"name":"Brocoli","qty":500,"unit":"g"}],"steps":[{"instruction":"Cuire et mixer","timeSec":900,"temp":"100°C","speed":"1","reverse":false}]}]}'
            }
        }
        $script:attempt = 0
        $recs = Invoke-OllamaExtract -Text 'Ingrédients: 500 g brocoli' -SourceName 'LivreTest' -NotebookTag 'Notebook Keto' -Model 'qwen2.5:7b' -Retries 2 -HttpPost $stubRetryOk
        Assert-Equal $recs.Count 1
        Assert-Equal (Test-RecipeSchema $recs[0]).Count 0
        Assert-Equal $recs[0].category 'Soupes & Potages'

        $stubAlwaysFail = {
            param($Url, $Body, $TimeoutSec)
            throw [System.Net.Http.HttpRequestException]::new('Ollama unreachable')
        }
        Assert-Throws {
            Invoke-OllamaExtract -Text 'Ingrédients: 500 g brocoli' -SourceName 'LivreTest' -NotebookTag 'Notebook Keto' -Model 'qwen2.5:7b' -Retries 1 -HttpPost $stubAlwaysFail
        } 'Ollama'
    }
}
