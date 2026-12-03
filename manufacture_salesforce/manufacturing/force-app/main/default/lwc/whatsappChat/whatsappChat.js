import { LightningElement, api, wire } from 'lwc';
import { getRecord, getFieldValue, notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getChat from '@salesforce/apex/WhatsAppChatController.getChat';
import sendMessage from '@salesforce/apex/WhatsAppChatController.sendMessage';
import setMode from '@salesforce/apex/WhatsAppChatController.setMode';
import markRead from '@salesforce/apex/WhatsAppChatController.markRead';

import CHAT_MODE from '@salesforce/schema/Lead.Chat_Mode__c';
import WHATSAPP_NUMBER from '@salesforce/schema/Lead.WhatsApp_Number__c';
import Q1 from '@salesforce/schema/Lead.Question_1__c';
import Q2 from '@salesforce/schema/Lead.Question_2__c';
import Q3 from '@salesforce/schema/Lead.Question_3__c';
import Q4 from '@salesforce/schema/Lead.Question_4__c';
import Q5 from '@salesforce/schema/Lead.Question_5__c';
// The 5 qualification answers: "Take over" is enabled only when all are filled.
const QUESTION_FIELDS = [Q1, Q2, Q3, Q4, Q5];
const FIELDS = [CHAT_MODE, WHATSAPP_NUMBER, ...QUESTION_FIELDS];
/** How often the chat checks the Node server for new messages / status changes. */
const POLL_MS = 3000;
const TICKS = { sent: '✓', delivered: '✓✓', read: '✓✓ read', failed: '⚠ failed', queued: '…' };

export default class WhatsappChat extends LightningElement {
    @api recordId;

    messages = [];
    hasMore = false;
    canSendFreeText = true;
    chatMode = 'Bot';
    assignedAgent;
    lead;
    draft = '';
    loading = false;
    busy = false;
    error;

    @wire(getRecord, { recordId: '$recordId', fields: FIELDS })
    wiredLead({ data, error }) {
        if (data) {
            this.lead = data;
            this.chatMode = getFieldValue(data, CHAT_MODE) || this.chatMode;
        } else if (error) {
            this.error = this.message(error);
        }
    }

    pollTimer;
    polling = false;

    connectedCallback() {
        this.load(true);
        // Timer first, so nothing below can stop auto-refresh from starting.
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        this.pollTimer = setInterval(() => this.poll(), POLL_MS);
        try {
            this.visibilityHandler = () => {
                if (!this.isHidden()) this.poll();
            };
            document.addEventListener('visibilitychange', this.visibilityHandler);
        } catch (e) {
            this.visibilityHandler = undefined;
        }
    }

    disconnectedCallback() {
        clearInterval(this.pollTimer);
        try {
            if (this.visibilityHandler) document.removeEventListener('visibilitychange', this.visibilityHandler);
        } catch (e) {
            // ignore
        }
    }

    isHidden() {
        try {
            return document.visibilityState === 'hidden';
        } catch (e) {
            return false;
        }
    }

    /** Silent refresh: only while the tab is visible and nothing else is running; updates the view only on change. */
    async poll() {
        if (this.isHidden() || this.polling || this.busy || this.loading || !this.recordId) return;
        this.polling = true;
        try {
            const res = await getChat({ leadId: this.recordId, before: null });
            const before = this.signature(this.messages);
            const oldCount = this.messages.length;
            const atBottom = this.isAtBottom();
            this.applyChat(res, false, true);
            if (this.signature(this.messages) !== before) {
                if (atBottom) this.scrollToBottom();
                if (this.messages.length !== oldCount) {
                    // the bot may have saved answers: refresh the Lead fields (5/5 count, Take over)
                    notifyRecordUpdateAvailable([{ recordId: this.recordId }]);
                    markRead({ leadId: this.recordId }).catch(() => {});
                }
            }
            if (this.error) this.error = undefined;
        } catch (e) {
            // keep the current chat on screen; show the problem only if there is nothing to show
            console.warn('[whatsappChat] auto-refresh failed', this.message(e));
            if (!this.messages.length) this.error = this.message(e);
        } finally {
            this.polling = false;
        }
    }

    signature(list) {
        return list.map((m) => `${m.id}:${m.status}`).join('|');
    }

    isAtBottom() {
        const box = this.refs.messages;
        return !box || box.scrollHeight - box.scrollTop - box.clientHeight < 40;
    }

    // ------------------------------------------------------------ data

    async load(markAsRead) {
        this.loading = true;
        this.error = undefined;
        try {
            const res = await getChat({ leadId: this.recordId, before: null });
            this.applyChat(res, false);
            this.scrollToBottom();
            if (markAsRead) {
                markRead({ leadId: this.recordId }).catch(() => {});
            }
        } catch (e) {
            this.error = this.message(e);
        } finally {
            this.loading = false;
        }
    }

    async handleLoadOlder() {
        if (!this.messages.length) return;
        this.busy = true;
        try {
            const res = await getChat({ leadId: this.recordId, before: this.messages[0].createdAt });
            this.applyChat(res, true);
        } catch (e) {
            this.error = this.message(e);
        } finally {
            this.busy = false;
        }
    }

    applyChat(res, older, merge) {
        const page = res.messages || [];
        if (older) {
            this.messages = [...page, ...this.messages];
        } else if (merge && page.length && this.messages.length > page.length) {
            // keep the older messages already loaded with "Load older messages"
            const firstNew = page[0].createdAt;
            const kept = this.messages.filter((m) => m.createdAt < firstNew && !page.some((p) => p.id === m.id));
            this.messages = [...kept, ...page];
        } else {
            this.messages = page;
        }
        if (!older && !(merge && this.messages.length > page.length)) this.hasMore = !!res.hasMore;
        else if (older) this.hasMore = !!res.hasMore;
        this.canSendFreeText = res.canSendFreeText !== false;
        this.assignedAgent = res.assignedAgent;
        const previous = this.chatMode;
        if (res.chatMode) this.chatMode = res.chatMode;
        if (previous !== this.chatMode) notifyRecordUpdateAvailable([{ recordId: this.recordId }]);
    }

    // ------------------------------------------------------------ actions

    handleReload() {
        this.load(true);
    }

    handleDraft(event) {
        this.draft = event.target.value;
    }

    handleKeyDown(event) {
        if (event.key === 'Enter' && (event.ctrlKey || event.metaKey)) {
            event.preventDefault();
            this.handleSend();
        }
    }

    async handleSend() {
        const text = (this.draft || '').trim();
        if (!text || this.sendDisabled) return;
        this.busy = true;
        this.error = undefined;
        try {
            await sendMessage({ leadId: this.recordId, text });
            this.draft = '';
            await this.load(false);
        } catch (e) {
            this.toast('Message not sent', this.message(e), 'error');
        } finally {
            this.busy = false;
        }
    }

    handleTakeOver() {
        this.changeMode('Agent', 'You are now handling this chat. The bot will stay silent.');
    }

    handleReturnToBot() {
        this.changeMode('Bot', 'The bot is handling this chat again.');
    }

    async changeMode(mode, successText) {
        this.busy = true;
        this.error = undefined;
        try {
            const res = await setMode({ leadId: this.recordId, mode, note: null });
            this.chatMode = res.chatMode || mode;
            notifyRecordUpdateAvailable([{ recordId: this.recordId }]);
            this.toast(mode === 'Agent' ? 'Taken over' : 'Handed back', successText, 'success');
            await this.load(false);
        } catch (e) {
            this.toast('Could not change who handles the chat', this.message(e), 'error');
        } finally {
            this.busy = false;
        }
    }

    // ------------------------------------------------------------ view

    get isAgentMode() {
        return this.chatMode === 'Agent';
    }

    get answeredCount() {
        if (!this.lead) return 0;
        return QUESTION_FIELDS.filter((f) => {
            const v = getFieldValue(this.lead, f);
            return v !== null && v !== undefined && String(v).trim() !== '';
        }).length;
    }

    get qualificationComplete() {
        return this.answeredCount === QUESTION_FIELDS.length;
    }

    get takeOverDisabled() {
        return this.busy || !this.hasNumber || !this.qualificationComplete;
    }

    get takeOverTitle() {
        return this.qualificationComplete
            ? 'Take over the chat from the bot'
            : `Available when all 5 qualification questions are answered (${this.answeredCount}/5)`;
    }

    get hasNumber() {
        return !this.lead || !!getFieldValue(this.lead, WHATSAPP_NUMBER);
    }

    get bannerClass() {
        return 'banner ' + (this.isAgentMode ? 'banner-agent' : 'banner-bot');
    }

    get bannerIcon() {
        return this.isAgentMode ? 'utility:user' : 'utility:bot';
    }

    get bannerText() {
        if (this.isAgentMode) {
            return (this.assignedAgent ? this.assignedAgent : 'An agent') + ' is handling this chat. The bot is silent.';
        }
        if (!this.qualificationComplete) {
            return `The bot (Amun) is handling this chat. Take over is available once all 5 qualification questions are answered (${this.answeredCount}/5).`;
        }
        return 'The bot (Amun) is handling this chat. Click "Take over" to reply yourself.';
    }

    get composerDisabled() {
        return this.busy || !this.isAgentMode || !this.canSendFreeText;
    }

    get sendDisabled() {
        return this.composerDisabled || !(this.draft || '').trim();
    }

    get composerPlaceholder() {
        if (!this.isAgentMode) return 'Take over the chat to reply…';
        if (!this.canSendFreeText) return 'More than 24 hours since the customer last wrote. Free-text replies are not allowed.';
        return 'Type a reply… (Ctrl+Enter to send)';
    }

    get isEmpty() {
        return !this.loading && !this.error && this.messages.length === 0;
    }

    get viewMessages() {
        return this.messages.map((m, i) => {
            const sender = m.sender;
            const isSystem = sender === 'system';
            const incoming = sender === 'user';
            let who = 'Customer';
            let bubble = 'bubble bubble-user';
            if (sender === 'ai') {
                who = 'Bot (Amun)';
                bubble = 'bubble bubble-ai';
            } else if (sender === 'human_agent') {
                who = m.agentName || 'Agent';
                bubble = 'bubble bubble-agent';
            }
            if (m.status === 'failed') bubble += ' bubble-failed';
            return {
                key: m.id || 'm' + i,
                text: m.text,
                who,
                isSystem,
                rowClass: 'row ' + (isSystem ? 'row-system' : incoming ? 'row-in' : 'row-out'),
                bubbleClass: bubble,
                time: this.formatTime(m.createdAt),
                ticks: incoming ? '' : TICKS[m.status] || ''
            };
        });
    }


    // ------------------------------------------------------------ helpers

    formatTime(value) {
        if (!value) return '';
        const d = new Date(value);
        if (isNaN(d.getTime())) return '';
        const sameDay = d.toDateString() === new Date().toDateString();
        return sameDay
            ? d.toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })
            : d.toLocaleString([], { day: '2-digit', month: 'short', hour: '2-digit', minute: '2-digit' });
    }

    scrollToBottom() {
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        requestAnimationFrame(() => {
            const box = this.refs.messages;
            if (box) box.scrollTop = box.scrollHeight;
        });
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }

    message(e) {
        if (!e) return 'Unknown error';
        if (e.body && e.body.message) return e.body.message;
        if (Array.isArray(e.body) && e.body.length) return e.body.map((x) => x.message).join(', ');
        return e.message || String(e);
    }
}
