// Model definition: the Microsoft Foundry (Azure OpenAI) model used by the agent.
//
// Env vars (set in .env locally, and in Vercel → Settings → Environment Variables):
//   AZURE_API_KEY          — Foundry key (read automatically by @ai-sdk/azure)
//   AZURE_RESOURCE_NAME    — Foundry resource name, e.g. "cvfilesrag-resource" (read automatically)
//   AZURE_DEPLOYMENT_NAME  — deployment to call; defaults to "gpt-5-mini"
import { azure, type OpenAILanguageModelResponsesOptions } from '@ai-sdk/azure'

// Underlying model running in the deployment. The SDK uses this to detect capabilities
// (gpt-5-mini is a reasoning model: no temperature/topP). Keep it in sync with Foundry.
export const MODEL_ID = 'gpt-5-mini'

export const DEPLOYMENT_NAME = process.env.AZURE_DEPLOYMENT_NAME || MODEL_ID

export const model = azure(DEPLOYMENT_NAME, { modelId: MODEL_ID })

// Pass as `providerOptions` to the agent / generateText / streamText.
// reasoningEffort: always 'medium' — follows the question order and the rules reliably.
// Never use 'minimal': it leaked internal details (question numbers, "according to my facts").
export const modelProviderOptions = {
  azure: {
    reasoningEffort: 'medium',
  } satisfies OpenAILanguageModelResponsesOptions,
}
