import json, numpy as np, scipy.stats as st, pandas as pd
import statsmodels.formula.api as smf, statsmodels.api as sm
a=[12.1,15.3,9.8,14.2,11.7,13.9,10.4]
b=[16.8,18.2,14.9,19.5,17.1,15.6]
c=[11.0,12.5,10.2,13.8,9.9,12.2,11.4,10.8]
tied_a=[3,4,4,5,6,6,7,9,10]
tied_b=[5,6,7,7,8,9,9,11,12,13]
big_a=list(np.round(np.random.default_rng(1).normal(10,2,25),3)); big_b=list(np.round(np.random.default_rng(2).normal(11.5,2.5,22),3))
out={}
w=st.ttest_ind(b,a,equal_var=False); out['welch_ba']=[w.statistic,w.df,w.pvalue]
out['mw_ba_exact']=st.mannwhitneyu(b,a,method='exact').pvalue
out['mw_ba_U']=st.mannwhitneyu(b,a,method='exact').statistic
out['mw_tied']=[st.mannwhitneyu(tied_a,tied_b,method='asymptotic',use_continuity=True).statistic, st.mannwhitneyu(tied_a,tied_b,method='asymptotic',use_continuity=True).pvalue]
out['mw_big']=[st.mannwhitneyu(big_a,big_b,method='asymptotic',use_continuity=True).pvalue]
out['mw_ac_exact']=st.mannwhitneyu(a,c,method='exact').pvalue
f=st.f_oneway(a,b,c,equal_var=False); out['welch_anova']=[f.statistic,f.pvalue]
k=st.kruskal(a,b,c); out['kw']=[k.statistic,k.pvalue]
k2=st.kruskal(tied_a,tied_b,[2,3,3,4,8]); out['kw_tied']=[k2.statistic,k2.pvalue]
pre=[10.2,11.5,9.8,12.3,10.9,11.1,9.5,10.7]; post=[12.0,12.9,10.1,14.2,11.8,12.6,10.9,11.0]
t=st.ttest_rel(post,pre); out['paired']=[t.statistic,t.pvalue]
wx=st.wilcoxon(post,pre,method='exact'); out['wilcoxon_exact']=[wx.statistic,wx.pvalue]
pre2=[1,2,3,4,5,6,7,8,9,10,11,12]; post2=[2,2,5,5,4,8,9,9,12,11,14,15]
wx2=st.wilcoxon(post2,pre2,method='approx',correction=True,zero_method='wilcox'); out['wilcoxon_approx']=[wx2.statistic,wx2.pvalue]
# two-way unbalanced
rng=np.random.default_rng(5)
rows=[]
for ga,ma in [('WT',0),('KO',2)]:
    for gb,mb in [('veh',0),('drug',1.5),('high',3)]:
        n={'WT':{'veh':5,'drug':6,'high':4},'KO':{'veh':7,'drug':5,'high':6}}[ga][gb]
        for i in range(n):
            y=10+ma+mb+(1.0 if (ga=='KO' and gb=='high') else 0)+rng.normal(0,1.2)
            rows.append((ga,gb,round(float(y),3)))
df=pd.DataFrame(rows,columns=['a','b','y'])
m=smf.ols('y ~ C(a, Sum)*C(b, Sum)',data=df).fit()
t3=sm.stats.anova_lm(m,typ=3)
out['twoway_rows']=rows
out['twoway']={k:[float(t3.loc[k,'sum_sq']),float(t3.loc[k,'df']),float(t3.loc[k,'F']),float(t3.loc[k,'PR(>F)'])] for k in ['C(a, Sum)','C(b, Sum)','C(a, Sum):C(b, Sum)']}
out['twoway_resid']=[float(t3.loc['Residual','sum_sq']),float(t3.loc['Residual','df'])]
out['data']={'a':a,'b':b,'c':c,'tied_a':tied_a,'tied_b':tied_b,'big_a':big_a,'big_b':big_b,'pre':pre,'post':post,'pre2':pre2,'post2':post2}
json.dump(out,open('ref.json','w'),indent=1,default=float)
print(json.dumps({k:v for k,v in out.items() if k not in ('data','twoway_rows')},default=float)[:1500])
