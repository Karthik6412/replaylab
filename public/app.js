const steps = [
  {name:"REVOKE",version:"2",intent:"Block eligibility",naiveDecision:"Blocked",naiveDetail:"Version 2 persisted",naiveFailed:false,naiveVerdict:"Invariant maintained",correctedDecision:"Blocked",correctedDetail:"Version 2 persisted"},
  {name:"SUBSCRIBE",version:"1",intent:"Replay older state",naiveDecision:"Eligible",naiveDetail:"Version regressed to 1",naiveFailed:true,naiveVerdict:"Invariant violated",correctedDecision:"Blocked",correctedDetail:"Version 2 preserved"}
];
const byId=id=>document.getElementById(id);
function renderStep(index){const s=steps[index];byId("event-name").textContent=s.name;byId("event-version").textContent=s.version;byId("event-intent").textContent=s.intent;byId("naive-decision").textContent=s.naiveDecision;byId("naive-detail").textContent=s.naiveDetail;byId("naive-verdict").textContent=s.naiveVerdict;byId("corrected-decision").textContent=s.correctedDecision;byId("corrected-detail").textContent=s.correctedDetail;document.querySelector(".state-card.naive").classList.toggle("failed",s.naiveFailed);byId("naive-verdict").className=`verdict ${s.naiveFailed?"bad":"ok"}`;document.querySelectorAll(".step-button").forEach((b,i)=>{const active=i===index;b.classList.toggle("active",active);b.setAttribute("aria-pressed",String(active));});}
document.querySelectorAll(".step-button").forEach((button,index)=>button.addEventListener("click",()=>renderStep(index)));
const configurationButtons = document.querySelectorAll(".config-button");

configurationButtons.forEach(button => {
  button.addEventListener("click", () => {
    const showVendorC = button.dataset.config === "c";
    byId("vendor-a-contract").hidden = showVendorC;
    byId("vendor-c-contract").hidden = !showVendorC;

    configurationButtons.forEach(option => {
      const selected = option === button;
      option.classList.toggle("active", selected);
      option.setAttribute("aria-pressed", String(selected));
    });
  });
});
