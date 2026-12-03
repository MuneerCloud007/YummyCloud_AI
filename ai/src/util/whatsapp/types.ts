// WhatsApp Cloud API webhook payload — only the parts we use.
// Docs: https://developers.facebook.com/docs/whatsapp/cloud-api/webhooks/components

export interface WebhookPayload {
  object: string // "whatsapp_business_account"
  entry?: {
    id: string
    changes?: { field: string; value: ChangeValue }[]
  }[]
}

export interface ChangeValue {
  messaging_product: 'whatsapp'
  metadata: {
    display_phone_number: string // our business number, digits only, e.g. "919876543210"
    phone_number_id: string // Meta's id for that number — used to send replies
  }
  contacts?: { wa_id: string; profile?: { name?: string } }[]
  messages?: IncomingWhatsAppMessage[]
  statuses?: MessageStatus[]
}

export interface IncomingWhatsAppMessage {
  id: string // wamid
  from: string // prospect's number, digits only
  timestamp: string // unix seconds
  type: 'text' | 'button' | 'interactive' | 'image' | 'audio' | 'video' | 'document' | 'sticker' | 'location' | 'contacts' | 'reaction' | 'unsupported' | string
  text?: { body: string }
  button?: { text: string; payload?: string }
  interactive?: {
    type: 'button_reply' | 'list_reply'
    button_reply?: { id: string; title: string }
    list_reply?: { id: string; title: string; description?: string }
  }
}

export interface MessageStatus {
  id: string // wamid of OUR message
  status: 'sent' | 'delivered' | 'read' | 'failed' | string
  recipient_id: string
  timestamp: string
  errors?: { code: number; title: string; message?: string }[]
}
