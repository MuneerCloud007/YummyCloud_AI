app.get("/verify", (req, res)=> {
    console.log(req.params, req.query);
    return res.status(200).send(req.query?.hub_challenge);
});


app.post("/verify", (req, res)=> {
  console.log("------------- New message recieved -------------------");
  const messageValueObj = req.body?.entry?.at(0)?.changes?.at(0)?.value;
  console.log(req.body?.entry?.at(0)?.changes?.at(0)?.value?.statuses);
    const userPhoneNumber = messageValueObj?.messages?.at(0)?.from;
    const userName = messageValueObj?.contacts?.at(0)?.profile?.name;
    const userMessage = messageValueObj?.messages?.at(0)?.text?.body;
    const replyMessage = Hello ${userName}, \n\nThanks for your message "${userMessage}". \n\nWe have received it successfully!;
    if(userPhoneNumber && userName && userMessage) sendWhatsAppMessage(userPhoneNumber, replyMessage)
    return res.status(200).send(req.query?.hub_challenge);
});